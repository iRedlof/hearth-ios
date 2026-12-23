import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// Settings of the runtime that production takes from the add-on options and tests replace.
public struct BrainRuntimeConfig: Sendable {
    /// The HA time zone: "today" and the 03:00 prune are local to it.
    public let timeZone: TimeZone
    /// Event detail older than this is pruned daily (at least 1).
    public let retentionDays: Int
    /// The NTP gate (carry-forward item 4).
    public let clockSync: any BrainClockSync
    public let logSink: BrainLog.Sink
    /// Log lines below this level are dropped (the add-on's `log_level` option).
    public let logLevel: BrainLog.Level
    /// When watch-only began (`DeviceIdentity.createdAt` in production); nil: the first boot of
    /// this process.
    public var watchOnlySince: Date?
    /// The map read's cadence while a run is active (the add-on's read-rate options).
    public let runCadence: RunCadence
    /// The directory fsync behind every /data write (a seam for tests).
    var directorySync: OwnerOnlyFile.DirectorySync = OwnerOnlyFile.systemDirectorySync
    /// The file operations behind settings.json and run.json (a seam for tests).
    var keptFiles = KeptFileOps.system
    /// The APNs clients the pushes go through, and the pause between push retries (seams: tests
    /// stub APNs and never wait).
    var apnsClients = ApnsClients.production
    var pushPause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Seconds since the system booted: a clock wall-clock steps never move (QA-45's 12 h mark; a
    /// seam for tests).
    var uptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Where each change of the published Auto owner is announced (QA-72, F-90: Home Assistant's
    /// `hearth_brain_lease_changed`); nil: nowhere (outside the Supervisor).
    public var leaseEvents: (any AutoLeaseEvents)?

    public init(
        timeZone: TimeZone = .current,
        retentionDays: Int = ReadPolicy.defaultRetentionDays,
        clockSync: any BrainClockSync = SystemClockSync(),
        logSink: @escaping BrainLog.Sink = BrainLog.standardOutput,
        logLevel: BrainLog.Level = .info,
        watchOnlySince: Date? = nil,
        runCadence: RunCadence = RunCadence()
    ) {
        self.timeZone = timeZone
        self.retentionDays = max(1, retentionDays)
        self.clockSync = clockSync
        self.logSink = logSink
        self.logLevel = logLevel
        self.watchOnlySince = watchOnlySince
        self.runCadence = runCadence
    }
}

/// The brain's reader loop, and the executor of the owner's ChargePoint actions.
///
/// - Keeps the ChargePoint session alive: signs in with the saved password through
///   `SignInMachine`, rolls the cookie jar from every reply and keeps it in `session.json`.
/// - Reads the map host's `user_status` every 5 min and the account host's profile every 30
///   min (spec §5.3, no run), records every call, and shows a waitlist joined elsewhere as
///   "seen, not owned". During a run the map read follows the run's cadence (`RunCadence`).
/// - **Acts only when asked and never while watch-only is on**: join, leave, accept, snooze,
///   unsnooze, still and done are sent only by `perform(_:)`, for one owner command
///   (`BrainActions.swift`) or one step of Auto, which the owner turned on for the run
///   (`AccountRuntime+Auto.swift`), and only when `actsAllowed`.
/// - Prunes event detail daily at 03:00 local time.
///
/// Every ChargePoint call goes through the injected `transport`: production must pass
/// `cpNoRedirectTransport` (carry-forward item 1), never `CpClient.urlSessionTransport`.
///
/// Everything that touches ChargePoint or the sign-in machine runs one at a time (`tick`, the
/// owner's "Sign in now" and credential changes), so no machine call ever interleaves with
/// another across a suspension. `snapshot()` only reads.
public actor AccountRuntime {
    /// The account this runtime is, and everything it was built from (`AccountContext`).
    public nonisolated let id: AccountId
    public nonisolated let role: BrainRole
    let context: AccountContext
    let store: EventStore
    let credentials: any CredentialVault
    let transport: CpClient.Transport
    let clock: any BrainClock
    let udid: String
    let secrets: SecretRegistry
    let config: BrainRuntimeConfig
    let log: BrainLog
    let paths: RuntimePaths
    let days: LocalDays
    /// The pushes to the owner's iPhone (Phase 3b): tokens, the APNs key and the send queue. It
    /// has no ChargePoint transport; `AccountRuntime+Push.swift` decides what it sends.
    public let pushes: PushCenter
    /// The account's event journal (`EventJournal`): every request, ChargePoint call, state
    /// change, push and sign-in, one JSON line each, kept 14 days.
    public nonisolated let journal: EventJournal

    /// The machine and what is kept beside it; nil until the clock is synchronized and the
    /// brain has booted.
    var signInState: SignInState?
    var session = SessionState.empty
    var saved: CpCredentials?
    var schedule: ReadSchedule?
    /// The single sign-in timer, always `machine.nextSignInAt` (carry-forward item 9).
    var signInTimer: Date?
    var spot: SeenSpot?
    /// The phone view's evidence and held-back side reads (ruling R22).
    var phone = PhoneTrack()
    /// The ports of the stations the last map reads listed (`StationPorts`), by charger.
    var stationPorts: [Int64: StationPorts] = [:]
    /// The owner's plug check waiting or running (`checkPlugs`); another one joins it.
    var plugCheck: UUID?
    /// The public station map's block back-off and the owner's hourly budget (`PublicMapGuard`).
    var publicMap = PublicMapGuard()
    /// A stop ChargePoint took, by its acknowledgement id, while its command still runs.
    var stopAck: Int64?
    /// The longest stop's acknowledgement is waited for (wall clock), outside the gate.
    var stopAckLimit: TimeInterval = StopAck.limit
    /// When the brain last had a good ChargePoint reading (the map or account host answered).
    var lastReadAt: Date?
    /// When the map was last read (the loop's or a command's re-read): an owner's refresh this
    /// recent pulls nothing forward (`LiveReadPolicy.refreshGap`).
    var lastMapReadAt: Date?
    /// The owner's last refresh, when the run's last reading answered it (the snapshot's `refreshed`).
    var refreshAnswer: RefreshAnswer?
    /// Until when the brain's Auto ownership holds with no further read (F-83, `AutoLease.swift`).
    var autoLeaseUntil: Date?
    /// The lease the latest usable map read vouches for: its next planned read + 60 s (F-83a).
    var autoLeaseCandidate: Date?
    /// The lease standing is a joinAuto's provisional one, which no reading bears out yet (F-90a,
    /// `startProvisionalAutoLease`); the next map read replaces it.
    var autoLeaseProvisional = false
    /// The reading a provisional lease is decided on: the join's own preflight (F-90b). Never the
    /// brain's latest reading (`auto.lastIdentity`), which it does not change.
    var provisionalIdentity: CpObservedIdentity?
    /// Ends a provisional lease that runs out with no read replacing it (`expireProvisionalAutoLease`).
    var provisionalExpiry: Task<Void, Never>?
    /// This act's join was confirmed by ChargePoint's reply itself (F-87: a 2xx that is neither a
    /// challenge nor delivery unknown), not settled by a re-read.
    var joinConfirmed = false
    /// The owner last announced to `leaseEvents` (F-90); a new process starts from "not the owner".
    var announcedAutoOwner = false
    let leaseEvents: (any AutoLeaseEvents)?
    /// A phone's refresh pulled the run's next read forward: the loop's next step (which makes that
    /// read) pushes its Live Activity with a new brain time, and the widgets at once on a change.
    var refreshPushOwed = false
    /// The Live Activity was shown the lapse (`pushRunState` found the session not live) and no good
    /// map read has come since (F-98b): the warning stays until one does, signed in again or not. A
    /// lapse mended within one step (a 401, signed in again at once) never sets it: no extra push.
    var signInLapsedSinceRead = false
    /// When each read an owner's refresh pulled forward was pulled, in the last hour (`LiveReadPolicy`).
    var refreshCalls: [Date] = []
    /// When each client last read the snapshot (`GET /v1/snapshot?client=`), in memory only.
    var clientReads: [SnapshotClient: Date] = [:]
    /// The owner's settings (settings.json). The defaults, so watch-only, until boot loads them.
    var settings = BrainSettings()
    /// The run the brain owns (run.json); nil: no run. Its phone is the one the pushes never
    /// forget or evict (`PushCenter.runPhone`).
    var runRecord: RunRecord? {
        didSet {
            pushes.runPhone.set(runRecord?.deviceId)
            context.runs.set(id, running: runRecord != nil)
            journalRunChange(from: oldValue)
        }
    }
    /// Why the run is ending (`finishRun`), for the journal's run-end line.
    var runEndReason: String?
    /// QA-74: a joinAuto is arming the run its join starts, so that run's start line waits for its
    /// Auto (`holdingRunStart`), and the run it started, while its line waits (`heldRunStart`).
    /// Memory only, on purpose: the hold lasts one act (the join's row, then Auto on, no ChargePoint
    /// call between them). A crash inside it loses only that run's `run` journal line; the run
    /// itself is in run.json, and its request, Auto and log lines are kept. Persisting it would add
    /// a file write to every joinAuto for that window.
    var holdingRunStart = false
    var heldRunStart: RunRecord?
    /// What the journal last logged of the readings (`JournalReading`).
    var journalReading: JournalReading?
    /// Readings in a row, mid-charge, still CHARGING but with no session (QA-56).
    var journalSessionMissing = 0
    /// Status replies in a row that did not map (`journalUnreadable`).
    var unreadableReplies = 0
    /// Status replies in a row that named stations without a state (`logStationsWithoutState`).
    var stationsWithoutState = 0
    /// Whether boot has loaded settings.json and run.json; until then they are not changed.
    var keptFilesLoaded = false
    /// Watch-only on was asked for before boot: applied right after the files are loaded.
    var pendingWatchOnlyOn = false
    /// How many watch-only requests have been made: an off that a newer one overtook while it
    /// waited for its turn writes nothing (`setWatchOnly`).
    var watchOnlyRequests = 0
    /// Boot found a newer brain's settings.json / run.json: the first save keeps it as `.newer`.
    var settingsNewerOnDisk = false
    var runNewerOnDisk = false
    /// Test seam: awaited at boot right after settings.json and run.json are adopted, before
    /// anything else can suspend (where an acting command could first see them).
    /// It runs while the settings/run file order (`keptFilesExclusively`, not re-entrant) is
    /// held: it must not call a file-changing method inline (that waits forever); start one in
    /// a task instead.
    var keptFilesLoadedHook: (@Sendable () async -> Void)?
    /// What the owner was last told. A sign-in alert ends with its cause (`clearSignInAlert`).
    var lastAlert: String?
    var bootedAt: Date?
    /// The brain's heartbeat, and whether this account was there before this start (QA-127; the host's).
    var uptime: BrainUptime?
    var wasHereBefore = false
    /// The outage the owner is still to be told of (`outage.json`), and when to try again.
    var outage: AccountOutage?
    var outageRetryAt = Date.distantPast
    var outageTries = 0
    /// When the "waiting for the clock" warning was last logged (it repeats hourly).
    var waitingForClockLoggedAt: Date?
    /// New sessions the map host refused in a row (the map read backs off while it does).
    var freshSessionRefusals = 0
    /// New sessions the account host refused in a row, and until when the account-host reads
    /// (place in line, profile) are skipped and ask for no sign-in because of it.
    var accountFreshRefusals = 0
    var accountBackoffUntil: Date?
    var directorySyncSkipLogged = false
    /// Credentials were saved since the last step (`saveCredentials`); the next step applies them.
    var credentialsChanged = false
    /// The credentials saved since could not be read back (reported once, retried every step).
    var credentialsUnreadable = false
    /// Test seam: runs right after the loop reads saved credentials back (a save can land then).
    var credentialsReadHook: (@Sendable () async -> Void)?
    /// The locations the last searches offered (`GET /v1/locations`); only these can be saved.
    /// Kept in memory only: a restart forgets them, and the owner searches again.
    var offeredLocations = OfferedLocations()
    /// The location searches running and recent (one at a time, a few a minute).
    var searches = SearchLimiter()
    /// Test seam: awaited right before the public stations call is sent.
    var stationsCallHook: (@Sendable () async -> Void)?
    /// Test seam: awaited right after a newer brain's settings.json is set aside (a suspension
    /// inside a settings save, before its write).
    /// It runs while the settings/run file order (`keptFilesExclusively`, not re-entrant) is
    /// held: it must not call a file-changing method inline (that waits forever); start one in
    /// a task instead.
    var settingsAsideHook: (@Sendable () async -> Void)?
    /// The owner request an action is running for (under the gate): every ChargePoint call made
    /// meanwhile, the sign-ins included, is a step of it (`recordCallStep`).
    var actionRequest: UUID?
    /// Test seam: awaited right before an action call's last watch-only check and its send.
    var actionSendHook: (@Sendable () async -> Void)?
    /// An owner command's re-read is owed until its row is done (`runCommandOnLane`): set while
    /// the command runs, so `attempt` leaves the re-read to after the row instead of before it.
    var deferReRead = false
    var reReadOwed = false
    /// The command being ended was refused for what its check read, and the view shows it (QA-212).
    var refusedCheckShown = false
    /// The request whose post-command re-read is running (the snapshot's `readingAfter`): its row
    /// is done, the view is not yet read again. The phone says "Joined · finding your place…".
    var readingAfter: UUID?
    /// A failed owed re-read, retried from the loop until it reads (`retryOwedReRead`).
    var reReadRetry: OwedReRead?
    /// An owner command ChargePoint confirmed but its re-read did not bear out (a join still not in
    /// line, a leave still in it, an offer unchanged): the snapshot's `corrected`, and the alert.
    var correction: BrainCorrection?
    /// Test seam: called with the request id once its row is done, before the re-read.
    var afterFinishHook: (@Sendable (UUID) async -> Void)?
    /// Whether the running action's own call may have reached ChargePoint: it left the brain and
    /// was not refused with a 401 (a 401 means nothing happened).
    var actionCallSent = false
    /// The offer the running action's last preflight showed (what its call answered).
    var actionPreflight: CpObservedIdentity?
    /// How the owner's last action ended, in plain words; the snapshot shows it when no other
    /// alert stands.
    var actionAlert: String?
    /// What Auto and the run keep in memory between readings (`AccountRuntime+Auto.swift`).
    var auto = AutoState()
    /// What the run's phone was last pushed (`AccountRuntime+Push.swift`).
    var pushTrack = PushTrack()
    /// The brain's time for the state the Live Activity shows (`LiveRevision`).
    var liveRevision = LiveRevision()
    /// Where on the phone the current run was started from (`LivePushStartPolicy`), for the run
    /// that started at `run`. Memory only: after a restart the grace has long passed.
    var runStartVia: (run: Date, via: BrainCommandVia?)?
    /// What the phones' widgets were last pushed for (`AccountRuntime+WidgetPush.swift`).
    var widgetMoment: WidgetMoment?
    /// The place-only widget pushes of the last day (`WidgetPlacePolicy`, 0.3.23).
    var widgetPlaceBudget = WidgetPlaceBudget()
    /// When the last pushed "numbers unavailable" was pushed away again (`WidgetNumbersPolicy`).
    var widgetNumbersBackAt: Date?
    /// A phone may show "numbers unavailable" with no push of its own: it read the view, or another widget
    /// push went out, while the words were true (`phonesMayDraw`). Their going is then pushed too.
    var widgetNumbersDrawn = false
    /// This runtime's copy of the station-detail book for the saved site (0.3.9), refreshed each
    /// step: the views read it without waiting on the shared book.
    var sharedKnown: [String: StationInfoEntry] = [:]
    /// The chargers this account's own sessions measured as shared (measured-chargers.json):
    /// never another account's.
    var measuredChargers: [String: MeasuredShared] = [:]
    /// The Excluded chargers page wants the badges until then (`wantStationInfo`).
    var stationInfoPageUntil: Date?
    /// When the next station-detail read may go, while one is due and wanted (the loop wakes then).
    var stationInfoNextAt: Date?
    /// The station-info.json save failure last logged (logged once per failure).
    var stationInfoSaveLogged: String?
    /// The live session's power track: move-by, the slowdown and the measurement (0.3.9).
    var power = PowerTrack()
    /// The move-by time of the session that just ended (its power track is cleared at the reading
    /// that shows it gone, before the run's end tells "Charging done", QA-07).
    var endedSessionMoveBy: Date?
    /// The ended session's charger (short name), for "Charging finished at …".
    var endedSessionCharger: String?
    /// The site's longest charge (`PortQueueConfigMaxChargingTime`, seconds), as an offer's detail
    /// last named it; nil until one has.
    var siteMaxCharging: Int?
    /// Whether "Full speed only" is available (`FullSpeedPolicy.fullSpeedEnabled`; a test seam).
    var fullSpeedEnabled = FullSpeedPolicy.fullSpeedEnabled
    /// What power.json holds now (it is written only when this changes).
    var powerKeptOnDisk: PowerKept?
    /// The live session's empty charging-detail replies (QA-45, `StaleNumbersWatch`).
    var staleNumbers = StaleNumbersWatch()
    /// Whether the surfaces say the live session's numbers cannot be had (QA-181).
    var numbersWords = ChargingNumbersWords()
    /// What the live charge shows of its ChargePoint session's age (QA-181).
    var chargeSession = ChargeSessionWatch()
    /// This account's last sign-in for stale charging numbers (stale-sign-in.json, F-67).
    var staleSignIn: StaleSignInMark?

    private var gate = FIFOGate()
    /// Every settings.json / run.json change, one at a time in call order
    /// (`keptFilesExclusively`).
    private var keptFilesGate = FIFOGate()
    private var nap: Task<Void, Error>?
    /// A `wakeEarly()` that came while no nap was running (during a tick): the next sleep is
    /// skipped, so the wake is never lost.
    private var wakePending = false
    private var looping = false

    /// The map read's cadence during a run: the add-on's, or the sandbox's own (`SandboxRules`).
    let runCadence: RunCadence
    /// The account was removed (`retire`): the loop and every later step do nothing.
    var retired = false
    /// Sandbox only: since when Auto has been on (its 45 min limit, `SandboxRules`).
    var sandboxAutoSince: Date?
    /// Boot found the account paused: the machine is brought up to date (`reconcile`, which may
    /// sign in) at the first step after the pause ends.
    var reconcileAfterPause = false
    /// When a phone last called this account (`notePhoneCall`); the dormancy clock.
    var lastPhoneCallAt: Date
    /// When the next daily self-check runs (`selfCheckIfDue`); nil until the first step.
    var nextSelfCheck: Date?

    /// `context.store` must have been opened with `context.secrets` as its secret source
    /// (`{ await secrets.all() }`), and `context.credentials` must register into the same
    /// `secrets`, so everything the runtime learns is redacted from the store and the log alike
    /// (carry-forward items 10 and 13). Every file it keeps is in `context.directory`.
    init(context: AccountContext, config: BrainRuntimeConfig = BrainRuntimeConfig()) {
        self.context = context
        leaseEvents = config.leaseEvents
        id = context.id
        role = context.role
        store = context.store
        credentials = context.credentials
        let journal = EventJournal(directory: context.directory.appendingPathComponent(JournalPolicy.directoryName),
                                   timeZone: config.timeZone, secrets: context.secrets)
        self.journal = journal
        transport = CpCallJournal.wrapping(context.transport, journal: journal, clock: context.clock)
        clock = context.clock
        udid = context.udid
        secrets = context.secrets
        self.config = config
        runCadence = SandboxRules.cadence(context.role, configured: config.runCadence)
        lastPhoneCallAt = context.phoneSeenAt ?? context.clock.now()
        log = BrainLog(secrets: secrets, clock: clock, sink: config.logSink, minimumLevel: config.logLevel,
                       prefix: "[\(context.id.rawValue)] ")
        paths = RuntimePaths(directory: context.directory)
        days = LocalDays(timeZone: config.timeZone)
        pushes = PushCenter(directory: context.directory, keyDirectory: context.keyDirectory, secrets: secrets,
                            store: store, log: log, clock: clock, clients: config.apnsClients,
                            pause: config.pushPause, directorySync: config.directorySync, journal: journal)
    }

    // MARK: - The loop

    /// One scheduling step: does whatever is due now, then returns when the next step is due
    /// (always in the future). Tests drive the runtime with this and a manual clock.
    @discardableResult
    public func tick() async -> Date {
        await exclusively { await self.step() }
    }

    /// The production loop: `tick`, then sleep until the next step or until the owner's request
    /// changes the plan. Returns promptly when its task is cancelled (the Supervisor's SIGTERM):
    /// a call in flight is cancelled with it, and nothing is left running.
    public func run() async {
        guard !looping else {
            await log.error("run() is already running; the second call returns")
            return
        }
        looping = true
        defer { looping = false }
        await log.info("Hearth Brain \(BrainVersion.current) started")
        while !Task.isCancelled, !retired {
            let wake = await tick()
            do {
                try await sleep(until: wake)
            } catch {
                break // `sleep` throws only when this task is cancelled: stop.
            }
        }
        await log.info("Hearth Brain loop stopped")
    }

    private func step() async -> Date {
        let now = clock.now()
        guard !retired else { return now + ReadPolicy.mapEvery }
        guard await bootIfReady(at: now) else { return now + ClockSyncPolicy.recheck }
        await tellOutageIfOwed(at: now)
        // A paused account makes no ChargePoint call, nor does a dormant one of its own accord:
        // only the prune runs (`AccountHost`, `DormancyPolicy`).
        guard !context.pause.isOn, !isDormant(at: now) else {
            await pruneIfDue()
            await selfCheckIfDue()
            await announceAutoLeaseIfChanged() // a pause or dormancy clears the owner (F-90)
            return nextWake()
        }
        // ChargePoint's shared flags from the saved cache, before anything decides (Auto, a join).
        await refreshSharedKnown()
        if reconcileAfterPause {
            reconcileAfterPause = false
            await reconcile(at: now)
        }
        // The owner saved new credentials: their sign-in is the owner's, not the background's.
        await CpLane.working(.joinLeave) { await applySavedCredentialsIfChanged() }
        schedule = schedule?.normalized(at: now, days: days)
        // Each job checks the clock itself (calls take time); a cancelled task starts no more.
        // A session token lost while signed in (a reply cleared `coulomb_sess`) is revived
        // before and after each read, so it can never halt the loop. Every call is on the
        // loop's lane (`loopLane`); Auto's steps answer offers (lane 1).
        let lane = loopLane(at: now)
        await CpLane.working(lane) {
            await endHoldIfDue()
            if !Task.isCancelled { await reviveLostSession() }
            if !Task.isCancelled { await fireTimerIfDue() }
            // After the timer: a slow retry read never delays a due Auto step.
            if !Task.isCancelled { await retryOwedReRead() }
            if !Task.isCancelled { await readMapIfDue() }
            if !Task.isCancelled { await reviveLostSession() }
        }
        if !Task.isCancelled {
            await CpLane.working(runRecord == nil ? lane : .offerWindow) { await advanceRun() }
            // After Auto's step too: a restored run is first borne out there (F-83a N3).
            await renewAutoLease(at: clock.now())
        }
        if !Task.isCancelled { await enforceSandboxLimits() }
        if !Task.isCancelled { await alertMoveByIfDue() }
        if !Task.isCancelled { await alertNotDrawingIfDue() }
        let refreshed = refreshPushOwed
        refreshPushOwed = false
        if !Task.isCancelled { await pushRunState(force: refreshed) }
        if !Task.isCancelled { await pushWidgetsIfChanged(urgent: refreshed) }
        if !Task.isCancelled { await payOwedEndsIfDue() }
        await CpLane.working(loopLane(at: clock.now())) {
            if !Task.isCancelled { await readAccountIfDue() }
            if !Task.isCancelled { await reviveLostSession() }
        }
        if !Task.isCancelled { await readStationInfoIfDue() }
        if !Task.isCancelled { await pruneIfDue() }
        if !Task.isCancelled { await selfCheckIfDue() }
        await announceAutoLeaseIfChanged()
        return nextWake()
    }

    /// The gate lane of the loop's own calls (spec §4): with no run, the background (lane 4);
    /// during a run, run reads (lane 3), or the offer window (lane 1) from `RunCadence.deadlineLead`
    /// before a known deadline until it passes.
    func loopLane(at now: Date) -> GateLane {
        guard runRecord != nil else { return .background }
        guard let ms = auto.lastIdentity?.deadlineMs else { return .runRead }
        let due = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        return now >= due - RunCadence.deadlineLead && now <= due ? .offerWindow : .runRead
    }

    /// Stops the loop for good (the account is being removed): waits for a step or command in
    /// flight to finish (`exclusively`), so nothing is half-written, then no step runs again.
    public func retire() async {
        await exclusively { retired = true }
        await journal.close()
        wakeEarly()
    }

    /// The account is gone: its run is no other account's concern (`ActiveRuns`).
    func forgetRun() { context.runs.set(id, running: false) }

    /// Whether `retire` has run.
    public var isRetired: Bool { retired }

    /// The earliest due job, at least `shortestNap` and at most one map period away (so a
    /// clock step is re-checked within five minutes).
    private func nextWake() -> Date {
        let now = clock.now()
        var due: [Date] = []
        // Paused or dormant: no read and no sign-in runs (`step`), so neither deadline may pull the
        // wake in (an overdue one would wake the loop every second for nothing).
        let calling = !context.pause.isOn && !isDormant(at: now)
        // The daily self-check reads only the journal: it runs paused or dormant too.
        if let nextSelfCheck { due.append(nextSelfCheck) }
        if let schedule {
            due.append(schedule.nextPrune)
            // The sandbox reads only during a run (`ReadSchedule.idleReads`).
            let reads = calling && session.isLive && (schedule.idleReads || runRecord != nil)
            if reads { due += [schedule.nextMap, schedule.nextAccount] }
        }
        // An owner command's re-read that failed is retried soon (`ReReadRetry`, 0.3.14).
        if calling, session.isLive, let retry = reReadRetry { due.append(retry.next) }
        // A reading Auto has not seen yet (the re-read after its own step) is taken at once.
        if calling, auto.pending != nil { due.append(now) }
        // The damaged-file hold's end (`endHoldIfDue`) and the timer are acted on only while calling.
        if calling {
            if let hold = signInState?.holdUntil {
                due.append(hold)
            } else if let timer = signInTimer {
                due.append(timer)
            }
        }
        // F-98b: a lapsed charging card ends at its cap (60 min after the last good read), so the
        // loop wakes then even with no read due. Never a time already past.
        if let shown = pushTrack.shown, shown.signInLapsed == true, let checked = shown.checkedAt {
            let cap = checked.addingTimeInterval(CP_LIVE_LAPSE_CAP_SECONDS)
            if cap > now { due.append(cap) }
        }
        // ...and after a restart, from the kept last good read (run.json).
        if !session.isLive, !pushTrack.endSent, let since = runRecord?.lapseCheckedAt {
            let cap = since.addingTimeInterval(CP_LIVE_LAPSE_CAP_SECONDS)
            if cap > now { due.append(cap) }
        }
        // A station-detail read that is due and wanted (paced, `StationInfoPolicy`).
        if calling, let next = stationInfoNextAt { due.append(next) }
        // The move-by alert's time (15 min before the site's limit), while it is to come and the
        // session is live: never a time already past (that would wake the loop every second).
        if calling, let alertAt = power.moveByAlertAt, !power.moveByTold, alertAt > now,
           phone.evidence?.reading.observation.provider.charging?.sessionId == power.sessionId {
            due.append(alertAt)
        }
        // F-66b: the not-drawing alert's time, while it is to come and the session is live.
        if calling, let alertAt = power.notDrawingAlertAt, alertAt > now,
           phone.evidence?.reading.observation.provider.charging?.sessionId == power.sessionId {
            due.append(alertAt)
        }
        // A snooze's end: the widgets and the Live Activity are told the account is back in line.
        if let end = snoozeEnd() { due.append(end) }
        // A phone run still waiting for the phone's own Live Activity: woken at the grace's end,
        // to start it by push (`LivePushStartPolicy`).
        if let record = runRecord, !pushTrack.pushedActivity {
            let graceEnd = record.startedAt + LivePushStartPolicy.tokenGrace
            if graceEnd > now { due.append(graceEnd) }
        }
        let earliest = due.min() ?? now + ReadPolicy.mapEvery
        return min(max(earliest, now + ReadPolicy.shortestNap), now + ReadPolicy.mapEvery)
    }

    /// Sleeps until `wake`, or until `wakeEarly()`. Throws when the task is cancelled.
    private func sleep(until wake: Date) async throws {
        if wakePending {
            wakePending = false
            try Task.checkCancellation()
            return
        }
        let clock = self.clock
        let sleeper = Task { try await clock.sleep(until: wake) }
        nap = sleeper
        defer { nap = nil }
        await withTaskCancellationHandler {
            // Its result is not needed: it ends by reaching `wake`, by `wakeEarly()` (cancelled),
            // or by this task's cancellation, which is checked just below.
            _ = await sleeper.result
        } onCancel: {
            sleeper.cancel()
        }
        try Task.checkCancellation()
    }

    /// Cuts the loop's sleep short so it re-plans at once (after the owner changed something).
    /// Called during a tick (no nap yet), it makes the next sleep return at once instead.
    func wakeEarly() {
        if let nap {
            nap.cancel()
        } else {
            wakePending = true
        }
    }

    // MARK: - One at a time

    /// Runs `body` with no other `exclusively` body running, in call order.
    func exclusively<T: Sendable>(_ body: () async throws -> T) async rethrows -> T {
        if !gate.claim() { await withCheckedContinuation { gate.wait($0) } }
        defer { gate.leave() }
        return try await body()
    }

    /// Runs `body` with no other settings.json / run.json change running, in call order. Each
    /// change reads the state it changes inside its body, so a change that suspends (a file set
    /// aside, a log line) can never be overtaken by a later one and then write a stale value
    /// over it. Separate from `exclusively`, so a step under that gate can still save. Never
    /// nested.
    func keptFilesExclusively<T: Sendable>(_ body: () async throws -> T) async rethrows -> T {
        if !keptFilesGate.claim() { await withCheckedContinuation { keptFilesGate.wait($0) } }
        defer { keptFilesGate.leave() }
        return try await body()
    }

    /// Changes waiting for `keptFilesExclusively` (a test seam).
    var keptFilesWaiting: Int { keptFilesGate.waiting }

    // MARK: - Recording

    /// Appends one event. A refused append is logged, never thrown: the loop goes on.
    func record(_ event: BrainEvent, at: Date) async {
        if let line = JournalEntry.mirroring(event, at: at) { journal.log(line) }
        do {
            try await store.append(event, at: at)
        } catch {
            await log.error("Could not record a \(event.kind) event: \(error)")
        }
    }

    /// Says `text` to the owner. Phase 1 has no push channel yet: it is logged, kept for the
    /// snapshot, and recorded.
    func raise(_ text: String) async {
        lastAlert = text
        await log.warning("Alert: \(text)")
        await record(.error(text), at: clock.now())
        // Sign-in failing during a run is the run's phone's to hear (spec §5.2).
        if Self.signInAlerts.contains(text) {
            await pushAlert(.signedOut, CpAlertContent(title: "ChargePoint sign-in is failing", body: text,
                                                       id: "cp.signIn"))
        }
    }

    /// The alerts the sign-in machine raises; each is about the password sign-in only.
    static let signInAlerts: Set<String> = [SignInPolicy.failingAlert, SignInPolicy.rejectedAlert]

    /// Drops a sign-in alert whose cause has ended (a sign-in succeeded, new credentials were
    /// saved, or they were forgotten). Any other alert is kept.
    func clearSignInAlert() {
        if let lastAlert, Self.signInAlerts.contains(lastAlert) { self.lastAlert = nil }
    }

    /// The alert the snapshot shows: a sign-in alert never stands beside a healthy sign-in (or
    /// beside no saved password, where there is nothing left to sign in with).
    func visibleAlert(health: SignInHealth?) -> String? {
        guard let lastAlert, Self.signInAlerts.contains(lastAlert) else { return lastAlert }
        return health == .signedIn || health == .noCredentials ? nil : lastAlert
    }
}

/// A first-in, first-out gate for an actor's async bodies: one holds it at a time; the others
/// wait in call order. Not thread-safe by itself: the owning actor isolates it.
struct FIFOGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var waiting: Int { waiters.count }

    /// Takes the gate when it is free; false: the caller must `wait`.
    mutating func claim() -> Bool {
        guard !busy else { return false }
        busy = true
        return true
    }

    /// Queues a caller; it holds the gate when resumed.
    mutating func wait(_ waiter: CheckedContinuation<Void, Never>) { waiters.append(waiter) }

    /// Hands the gate to the next waiter (it stays busy) or frees it.
    mutating func leave() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
