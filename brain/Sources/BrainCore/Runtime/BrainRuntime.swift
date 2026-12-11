import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// Settings of the runtime that production takes from the add-on options and tests replace.
public struct BrainRuntimeConfig: Sendable {
    /// Where session.json and signin.json live (the add-on's `/data`).
    public let dataDirectory: URL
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
    public let watchOnlySince: Date?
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

    public init(
        dataDirectory: URL = URL(fileURLWithPath: "/data", isDirectory: true),
        timeZone: TimeZone = .current,
        retentionDays: Int = ReadPolicy.defaultRetentionDays,
        clockSync: any BrainClockSync = SystemClockSync(),
        logSink: @escaping BrainLog.Sink = BrainLog.standardOutput,
        logLevel: BrainLog.Level = .info,
        watchOnlySince: Date? = nil,
        runCadence: RunCadence = RunCadence()
    ) {
        self.dataDirectory = dataDirectory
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
///   (`BrainRuntime+Auto.swift`), and only when `actsAllowed`.
/// - Prunes event detail daily at 03:00 local time.
///
/// Every ChargePoint call goes through the injected `transport`: production must pass
/// `cpNoRedirectTransport` (carry-forward item 1), never `CpClient.urlSessionTransport`.
///
/// Everything that touches ChargePoint or the sign-in machine runs one at a time (`tick`, the
/// owner's "Sign in now" and credential changes), so no machine call ever interleaves with
/// another across a suspension. `snapshot()` only reads.
public actor BrainRuntime {
    let store: EventStore
    let credentials: CredentialStore
    let transport: CpClient.Transport
    let clock: any BrainClock
    let udid: String
    let secrets: SecretRegistry
    let config: BrainRuntimeConfig
    let log: BrainLog
    let paths: RuntimePaths
    let days: LocalDays
    /// The pushes to the owner's iPhone (Phase 3b): tokens, the APNs key and the send queue. It
    /// has no ChargePoint transport; `BrainRuntime+Push.swift` decides what it sends.
    public let pushes: PushCenter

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
    /// When each client last read the snapshot (`GET /v1/snapshot?client=`), in memory only.
    var clientReads: [SnapshotClient: Date] = [:]
    /// The owner's settings (settings.json). The defaults, so watch-only, until boot loads them.
    var settings = BrainSettings()
    /// The run the brain owns (run.json); nil: no run. Its phone is the one the pushes never
    /// forget or evict (`PushCenter.runPhone`).
    var runRecord: RunRecord? {
        didSet { pushes.runPhone.set(runRecord?.deviceId) }
    }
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
    /// Whether the running action's own call may have reached ChargePoint: it left the brain and
    /// was not refused with a 401 (a 401 means nothing happened).
    var actionCallSent = false
    /// The offer the running action's last preflight showed (what its call answered).
    var actionPreflight: CpObservedIdentity?
    /// How the owner's last action ended, in plain words; the snapshot shows it when no other
    /// alert stands.
    var actionAlert: String?
    /// What Auto and the run keep in memory between readings (`BrainRuntime+Auto.swift`).
    var auto = AutoState()
    /// What the run's phone was last pushed (`BrainRuntime+Push.swift`).
    var pushTrack = PushTrack()

    private var gate = FIFOGate()
    /// Every settings.json / run.json change, one at a time in call order
    /// (`keptFilesExclusively`).
    private var keptFilesGate = FIFOGate()
    private var nap: Task<Void, Error>?
    /// A `wakeEarly()` that came while no nap was running (during a tick): the next sleep is
    /// skipped, so the wake is never lost.
    private var wakePending = false
    private var looping = false

    /// `store` must have been opened with `secrets` as its secret source (`{ await secrets.all() }`),
    /// and `credentials` must register into the same `secrets`, so everything the runtime
    /// learns is redacted from the store and the log alike (carry-forward items 10 and 13).
    init(store: EventStore, credentials: CredentialStore, transport: @escaping CpClient.Transport,
                clock: any BrainClock, udid: String, secrets: SecretRegistry,
                config: BrainRuntimeConfig = BrainRuntimeConfig()) {
        self.store = store
        self.credentials = credentials
        self.transport = transport
        self.clock = clock
        self.udid = udid
        self.secrets = secrets
        self.config = config
        log = BrainLog(secrets: secrets, clock: clock, sink: config.logSink, minimumLevel: config.logLevel)
        paths = RuntimePaths(directory: config.dataDirectory)
        days = LocalDays(timeZone: config.timeZone)
        pushes = PushCenter(directory: config.dataDirectory, secrets: secrets, store: store, log: log, clock: clock,
                            clients: config.apnsClients, pause: config.pushPause,
                            directorySync: config.directorySync)
    }

    /// The runtime as the add-on runs it: the wall clock, and `cpNoRedirectTransport` over the
    /// process's one `http` client for every ChargePoint call (carry-forward item 1), so production
    /// cannot be wired to a transport that follows redirects. Tests use the injectable `init`.
    public static func production(store: EventStore, credentials: CredentialStore, udid: String,
                                  secrets: SecretRegistry, http: CpHTTPClient,
                                  config: BrainRuntimeConfig = BrainRuntimeConfig()) -> BrainRuntime {
        BrainRuntime(store: store, credentials: credentials, transport: cpNoRedirectTransport(http), clock: WallClock(),
                     udid: udid, secrets: secrets, config: config)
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
        while !Task.isCancelled {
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
        guard await bootIfReady(at: now) else { return now + ClockSyncPolicy.recheck }
        await applySavedCredentialsIfChanged()
        schedule = schedule?.normalized(at: now, days: days)
        // Each job checks the clock itself (calls take time); a cancelled task starts no more.
        // A session token lost while signed in (a reply cleared `coulomb_sess`) is revived
        // before and after each read, so it can never halt the loop.
        await endHoldIfDue()
        if !Task.isCancelled { await reviveLostSession() }
        if !Task.isCancelled { await fireTimerIfDue() }
        if !Task.isCancelled { await readMapIfDue() }
        if !Task.isCancelled { await reviveLostSession() }
        if !Task.isCancelled { await advanceRun() }
        if !Task.isCancelled { await pushRunState() }
        if !Task.isCancelled { await readAccountIfDue() }
        if !Task.isCancelled { await reviveLostSession() }
        if !Task.isCancelled { await pruneIfDue() }
        return nextWake()
    }

    /// The earliest due job, at least `shortestNap` and at most one map period away (so a
    /// clock step is re-checked within five minutes).
    private func nextWake() -> Date {
        let now = clock.now()
        var due: [Date] = []
        if let schedule {
            due.append(schedule.nextPrune)
            if session.isLive { due += [schedule.nextMap, schedule.nextAccount] }
        }
        // A reading Auto has not seen yet (the re-read after its own step) is taken at once.
        if auto.pending != nil { due.append(now) }
        if let hold = signInState?.holdUntil {
            due.append(hold)
        } else if let timer = signInTimer {
            due.append(timer)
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
