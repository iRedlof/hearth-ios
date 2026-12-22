import APNSCore
import HearthCore
import Foundation

/// The brain's pushes to the owner's iPhone (Phase 3b): the registered tokens
/// (`/data/push-tokens.json`), the APNs key (`/data/apns-key.json`), one APNs client per
/// environment, and a queue sent one push at a time (`PushCenter+Send.swift`).
///
/// It holds no ChargePoint transport and reads no ChargePoint state: what to push is decided by
/// the runtime (`AccountRuntime+Push.swift`) from what it already read, so a push can never cause a
/// ChargePoint call. Every token and the key's PEM are registered with the `SecretRegistry`
/// before they are kept, so the redactor masks them everywhere.
public actor PushCenter {
    let tokensFile: URL
    /// `owed-live-end.json`: an end the run owes a push-started activity whose token had not come
    /// (QA-49, `OwedLiveEnd`).
    let owedEndFile: URL
    /// Those ends, by install, while owed (loaded with the tokens).
    var owedEnd: [String: OwedLiveEnd] = [:]
    /// The installs whose owed end is queued or being sent.
    var owedEndSending: Set<String> = []
    /// Each install's owed-end attempts: how many, the tokens the last went to, when the next may go.
    var owedEndAttempts: [String: OwedEndAttempts] = [:]
    let keyFile: URL
    let secrets: SecretRegistry
    let store: EventStore
    let log: BrainLog
    let clock: any BrainClock
    let clients: ApnsClients
    /// The pause between retries (a seam: tests do not wait).
    let pause: @Sendable (Duration) async throws -> Void
    let directorySync: OwnerOnlyFile.DirectorySync
    /// The run's phone, never forgotten or evicted (set by the runtime).
    nonisolated let runPhone: RunPhone
    /// The account's event journal: every push queued, coalesced, sent, failed or skipped.
    let journal: EventJournal?
    /// Test seam: awaited in `register` at its last suspension, right before the kept tokens are
    /// read (where a forget or a claim can land).
    var registrationHook: (@Sendable () async -> Void)?

    func setRegistrationHook(_ hook: (@Sendable () async -> Void)?) { registrationHook = hook }

    private var loaded = false
    var book = PushBook()
    /// Each phone's last command time as push-tokens.json has it (`noteCommand` writes it at most
    /// once a day while the phone stays the latest commander).
    private var storedCommandAt: [String: Date] = [:]
    var key: ApnsKey?
    /// One client per environment, made on first use, for `key`.
    var live: [PushEnvironment: any APNSClientProtocol] = [:]
    var queue: [PushJob] = []
    /// When each token was last sent to, within the rate window.
    var sends: [String: [Date]] = [:]
    /// Tokens APNs asked to slow down (429), until when.
    var heldUntil: [String: Date] = [:]
    /// Tokens another account holds now (`release`): a push waiting to retry is not sent to one.
    var released: Set<String> = []
    /// When each phone was last sent a widget push (`PushPolicy.widgetGap`).
    var lastWidgetAt: [String: Date] = [:]
    private var delayedWake: Task<Void, Never>?
    private var drainAgain = false
    var draining = false
    /// What became of each ticketed push, until the runtime takes them (`takeOutcomes`).
    var outcomes: [PushOutcome] = []
    /// The last "nothing sent because" line, logged once until the reason changes.
    var lastSkip: String?
    /// Since when each phone has registered no Live Activity token (QA-08), in memory only.
    private var activityLosses: [String: ActivityLoss] = [:]
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation

    /// `directory`: the account's (its push-tokens.json); `keyDirectory`: where the brain's one
    /// apns-key.json lives (the data root), `directory` when not given.
    init(directory: URL, keyDirectory: URL? = nil, secrets: SecretRegistry, store: EventStore, log: BrainLog,
         clock: any BrainClock, clients: ApnsClients = .production,
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                directorySync: @escaping OwnerOnlyFile.DirectorySync = OwnerOnlyFile.systemDirectorySync,
                runPhone: RunPhone = RunPhone(), journal: EventJournal? = nil) {
        tokensFile = directory.appendingPathComponent("push-tokens.json")
        owedEndFile = directory.appendingPathComponent(OwedLiveEnd.fileName)
        keyFile = (keyDirectory ?? directory).appendingPathComponent(Self.keyFileName)
        self.secrets = secrets
        self.store = store
        self.log = log
        self.clock = clock
        self.clients = clients
        self.pause = pause
        self.directorySync = directorySync
        self.runPhone = runPhone
        self.journal = journal
        (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: - What is registered

    /// The status, its target where a run started off the phone would go.
    public var status: PushStatus {
        get async { await status(.offPhone) }
    }

    /// The status, its target `audience`'s phone.
    func status(_ audience: PushAudience) async -> PushStatus {
        await current()
        let target: PushDevice? = switch audience {
        case .offPhone: book.offPhoneTarget
        case .device(let id): book.device(id)
        case .nobody: nil
        }
        return PushStatus(configured: key != nil, devices: book.devices.count, target: target.map(PushTarget.init))
    }

    func device(_ id: String?) async -> PushDevice? {
        await current()
        return book.device(id)
    }

    /// Since when the phone `deviceId` has registered no Live Activity token; nil when its
    /// latest named one, or it has not registered since the brain started.
    func activityLoss(of deviceId: String) -> ActivityLoss? { activityLosses[deviceId.lowercased()] }

    func dropActivityLoss(of deviceId: String) { activityLosses[deviceId] = nil }

    /// Where a run started off the phone is told (`PushBook.offPhoneTarget`).
    func offPhoneDevice() async -> PushDevice? {
        await current()
        return book.offPhoneTarget
    }

    /// The registered phone `deviceId` sent a brain command now: it is the phone in the owner's
    /// hand. Memory has every command; push-tokens.json is written when the phone was not already
    /// the latest commander, or its stored time is over `PushBook.commandWriteAfter` old (a phone
    /// tapping away does not write on every tap). A phone not registered is not kept. A file that
    /// cannot be written is logged and the time kept until the next write: the command goes on.
    func noteCommand(from deviceId: String) async {
        // Pruned after the command counts: a phone sending one is not silent.
        await ensureLoaded()
        await recordCommand(from: deviceId)
        await current()
    }

    private func recordCommand(from deviceId: String) async {
        guard book.device(deviceId) != nil else { return }
        let now = clock.now()
        let wasLatest = book.latestCommander?.deviceId == deviceId
        let storedAge = storedCommandAt[deviceId].map { now.timeIntervalSince($0) }
        let next = book.commanded(by: deviceId, at: now)
        guard !wasLatest || (storedAge ?? .infinity) > PushBook.commandWriteAfter else {
            await adopt(next)
            return
        }
        // Adopted before anything awaits, so a registration meanwhile is never overwritten.
        let saved = Result { try writeBook(next) }
        await adopt(next)
        if case .failure(let error) = saved {
            await log.error("push-tokens.json could not be saved after a command from \(PushDevice.label(deviceId)): \(error)")
        }
    }

    /// Keeps `device`'s tokens (replacing its earlier ones; none at all forgets it). The tokens are
    /// secrets before anything is written or logged.
    public func register(_ incoming: PushDevice) async throws {
        try await register(incoming, merge: PushRegistrationMerge())
    }

    /// A registration, merged with the phone's kept tokens (`PushRegistrationMerge`): a token the
    /// registration leaves out is kept, and journaled as kept.
    func register(_ incoming: PushDevice, merge: PushRegistrationMerge) async throws {
        // Pruned after the registration counts: a phone registering again is not silent.
        await ensureLoaded()
        // The new tokens are secrets first. From here to the write there is no suspension: the
        // kept tokens are read and merged on the book as it is now, so a forget (APNs' invalid
        // token, an unlink) or another install's claim that ran meanwhile is never undone by a
        // merge from an older book (a kept token is already a secret, from its own registration).
        await secrets.add(credentials: incoming.tokens)
        await registrationHook?()
        let before = book.device(incoming.deviceId)
        let (device, kept) = merge.merged(incoming, over: before)
        let reinstalled = book.reinstalls(of: device)
        let next = book.registering(device, keeping: runPhone.value)
        try writeBook(next)
        let id = device.deviceId.lowercased()
        activityLosses[id] = ActivityLoss.after(activityLosses[id], registering: device, at: clock.now())
        released.subtract(device.tokens)
        await adopt(next)
        // Again, now the book is written: a forget that ran at the suspension above may have
        // unregistered a token this registration sent and wrote back (adding is harmless).
        await secrets.add(credentials: device.tokens)
        for old in reinstalled {
            await log.info("\(old.label) is \(device.label) now: the same phone, reinstalled (its alert token)")
        }
        await logRegistration(device, before: before)
        journal?.log(.registration(device, kept: kept, at: clock.now()))
        await current()
    }

    private func logRegistration(_ device: PushDevice, before: PushDevice?) async {
        guard before.map({ !Self.sameTokens($0, device) }) ?? !device.hasNoTokens else { return }
        if device.hasNoTokens {
            await log.info("\(device.label) unregistered from pushes")
        } else {
            let parts = [device.alertToken.map { _ in "alerts" }, device.pushToStartToken.map { _ in "push-to-start" },
                         "\(device.activityTokens.count) Live Activity token(s)",
                       device.widgetToken.map { _ in "widgets" }].compactMap { $0 }
            await log.info("Push tokens registered for \(device.label) (\(device.environment.rawValue)): "
                + parts.joined(separator: ", "))
        }
    }

    /// The phone `deviceId` left this account (unlinked, linked elsewhere, or the account went):
    /// `ending`, when given, ends its Live Activity first (sent now, while its tokens are still
    /// known); then the phone is forgotten, with anything still queued for it. It is never
    /// pushed to from this account again, unless it registers here again.
    func forgetDevice(_ deviceId: String, ending: CpLiveContent?) async {
        await ensureLoaded()
        let id = deviceId.lowercased()
        guard let device = book.device(id) else { return }
        if let ending, !device.activityTokens.isEmpty {
            _ = await process(PushJob(deviceId: id, message: .liveEnd(ending, complete: false)))
        }
        queue.removeAll { $0.deviceId == id }
        activityLosses[id] = nil
        await clearOwedEnd(for: id, because: "the phone was unlinked")
        let next = PushBook(devices: book.devices.filter { $0.deviceId != id })
        let saved = Result { try writeBook(next) }
        await adopt(next)
        if case .failure(let error) = saved {
            await log.error("push-tokens.json could not be saved after forgetting \(device.label): \(error)")
        }
        await log.info("Forgot \(device.label): it left this account")
    }

    /// Keeps the owner's APNs key; the clients are made again with it.
    public func saveKey(_ new: ApnsKey) async throws {
        await ensureLoaded()
        try await Self.storeKey(new, at: keyFile, secrets: secrets, directorySync: directorySync)
        key = new
        await closeClients()
        await log.info("APNs key \(new.keyId) saved (team \(new.teamId))")
    }

    static let keyFileName = "apns-key.json"

    /// The one write of the brain's APNs key: a secret first, then apns-key.json (0600, atomic).
    static func storeKey(_ key: ApnsKey, at file: URL, secrets: SecretRegistry,
                         directorySync: @escaping OwnerOnlyFile.DirectorySync = OwnerOnlyFile.systemDirectorySync)
        async throws {
        await secrets.add(credentials: key.secretForms)
        try OwnerOnlyFile.write(try encoder.encode(key), to: file, directorySync: directorySync)
    }

    static func storeKey(_ key: ApnsKey, in directory: URL, secrets: SecretRegistry) async throws {
        try await storeKey(key, at: directory.appendingPathComponent(keyFileName), secrets: secrets)
    }

    /// The one removal of apns-key.json.
    static func eraseKey(at file: URL,
                         directorySync: @escaping OwnerOnlyFile.DirectorySync = OwnerOnlyFile.systemDirectorySync) throws {
        _ = try OwnerOnlyFile.remove(file, directorySync: directorySync)
    }

    static func eraseKey(in directory: URL) throws { try eraseKey(at: directory.appendingPathComponent(keyFileName)) }

    /// Another account's center saved (or forgot, nil) the brain's one key: this center uses it
    /// from now on, without writing the file again.
    public func adoptKey(_ new: ApnsKey?) async {
        await ensureLoaded()
        if let new { await secrets.add(credentials: new.secretForms) }
        guard key != new else { return }
        key = new
        await closeClients()
    }

    public func forgetKey() async throws {
        await ensureLoaded()
        try Self.eraseKey(at: keyFile, directorySync: directorySync)
        key = nil
        await closeClients()
        await log.info("APNs key forgotten; no pushes are sent until it is set again")
    }

    /// Shuts the APNs clients down (at the brain's stop).
    public func shutdown() async {
        delayedWake?.cancel()
        await closeClients()
    }

    // MARK: - The queue

    /// Queues `message` for `deviceId`. A Live Activity update still waiting for the same phone is
    /// replaced by this newer one, and a widget push by a newer widget push; an alert never is. A
    /// `ticket` asks for the result (`takeOutcomes`); `onResult` is told it.
    func enqueue(_ message: PushMessage, for deviceId: String, ticket: PushTicket? = nil, notBefore: Date? = nil,
                 why: String? = nil, onResult: (@Sendable (Bool) async -> Void)? = nil) {
        let replaced = queue.filter { $0.deviceId == deviceId && message.supersedes($0.message) }
        let kept = queue.filter { !($0.deviceId == deviceId && message.supersedes($0.message)) }
        // A replacement is never later than what it replaces: at once (nil) wins, else the earlier.
        let times = replaced.map(\.notBefore) + [notBefore]
        let due: Date? = times.contains { $0 == nil } ? nil : times.compactMap { $0 }.min()
        queue = kept + [PushJob(deviceId: deviceId, message: message, ticket: ticket, notBefore: due, why: why,
                                onResult: onResult)]
        if let journal {
            let now = clock.now()
            for job in replaced {
                journal.log(.push(job.message, deviceId: deviceId, outcome: "coalesced",
                                  note: "replaced by a newer \(message.kind)", why: job.why, at: now))
            }
            journal.log(.push(message, deviceId: deviceId, outcome: "queued",
                              note: due.map { "not before \($0.formatted(JournalTime.style))" }, why: why, at: now))
        }
        wake.yield()
    }

    /// Wakes the queue when the first waiting job is due (`PushJob.notBefore`).
    private func wakeWhenDue() {
        delayedWake?.cancel()
        guard let due = queue.compactMap(\.notBefore).min() else { return }
        let clock = self.clock
        delayedWake = Task { [weak self] in
            do { try await clock.sleep(until: due) } catch { return }
            await self?.poke()
        }
    }

    private func poke() { wake.yield() }

    /// Queues a widget push for every phone of this account with a widget token: each one's
    /// ChargePoint widget shows the account. Returns how many phones were queued. `urgent` (a
    /// command's result, an offer) goes at once; anything else waits out `PushPolicy.widgetGap`
    /// after the phone's last widget push, and a newer one replaces it while it waits.
    @discardableResult
    func enqueueWidgets(urgent: Bool = false) async -> Int {
        await current()
        let phones = book.devices.filter { $0.widgetToken != nil }
        let now = clock.now()
        for phone in phones {
            let after = lastWidgetAt[phone.deviceId].map { $0 + PushPolicy.widgetGap }
            let notBefore = urgent ? nil : after.flatMap { $0 > now ? $0 : nil }
            enqueue(.widgets, for: phone.deviceId, notBefore: notBefore)
        }
        return phones.count
    }

    /// The results of ticketed pushes since the last call, oldest first.
    func takeOutcomes() -> [PushOutcome] {
        defer { outcomes = [] }
        return outcomes
    }

    /// The production loop: sends whatever is queued, then waits for more. Returns when cancelled.
    public func run() async {
        for await _ in wakes {
            if Task.isCancelled { break }
            await drain()
        }
    }

    /// Sends everything queued, one push at a time, oldest first. Tests call it directly.
    func drain() async {
        // A wake while a drain runs is not lost: that drain looks at the queue again before it ends.
        guard !draining else {
            drainAgain = true
            return
        }
        draining = true
        defer { draining = false }
        defer { wakeWhenDue() }
        drainAgain = true
        while drainAgain, !Task.isCancelled {
            drainAgain = false
            await drainReady()
        }
    }

    private func drainReady() async {
        while !Task.isCancelled,
              let index = queue.firstIndex(where: { ($0.notBefore ?? .distantPast) <= clock.now() }) {
            let job = queue.remove(at: index)
            if case .widgets = job.message { lastWidgetAt[job.deviceId] = clock.now() }
            let ok = await process(job)
            await job.onResult?(ok)
            if let ticket = job.ticket, ticket.generation == OwedLiveEnd.ticketGeneration {
                await settleOwedEnd(job.deviceId, ticket: ticket, delivered: ok)
            } else if let ticket = job.ticket {
                outcomes.append(PushOutcome(ticket: ticket, kind: job.message.kind, ok: ok))
            }
            // An offer that could not ride on the activity is never lost: it goes as an alert.
            if !ok, case .liveUpdate(_, let alert?, _) = job.message {
                let fallback = PushMessage.alert(alert, timeSensitive: true)
                queue.insert(PushJob(deviceId: job.deviceId, message: fallback), at: 0)
                journal?.log(.push(fallback, deviceId: job.deviceId, outcome: "queued",
                                   note: "the Live Activity could not carry the offer", at: clock.now()))
            }
        }
    }

    var queued: [PushJob] { queue }

    // MARK: - Files

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Makes `next` the book; tokens it no longer holds stop being secrets (they are dead), but
    /// for `elsewhere`: another account's phone holds those.
    func adopt(_ next: PushBook, elsewhere: [String] = []) async {
        let gone = book.allTokens.filter { !next.allTokens.contains($0) }
        book = next
        let dead = gone.filter { !elsewhere.contains($0) }
        if !dead.isEmpty { await secrets.remove(credentials: dead) }
        for token in gone {
            sends[token] = nil
            heldUntil[token] = nil
        }
    }

    func writeBook(_ next: PushBook) throws {
        try OwnerOnlyFile.write(try Self.encoder.encode(PushTokenFile(devices: next.devices)), to: tokensFile,
                                directorySync: directorySync)
        storedCommandAt = Self.commandTimes(next)
    }

    private static func commandTimes(_ book: PushBook) -> [String: Date] {
        Dictionary(book.devices.compactMap { device in device.lastCommandAt.map { (device.deviceId, $0) } },
                   uniquingKeysWith: { first, _ in first })
    }

    /// Reads both files once. A file that does not load is logged and treated as absent: no phone
    /// (until one registers again), or no key (until the owner sets it again).
    func ensureLoaded() async {
        guard !loaded else { return }
        loaded = true
        if let file: PushTokenFile = await loadFile(tokensFile, what: "push-tokens.json",
                                                    fix: "no phone gets pushes until it registers again") {
            book = PushBook(loaded: file.devices, at: clock.now(), keeping: runPhone.value)
            storedCommandAt = Self.commandTimes(PushBook(devices: file.devices))
            await secrets.add(credentials: book.allTokens)
            // A file from before 0.2.8 gets its registration times written at once.
            if book.devices != file.devices { await saveAfterLoad() }
        }
        if let saved: ApnsKey = await loadFile(keyFile, what: "apns-key.json", fix: "set the APNs key again") {
            await secrets.add(credentials: saved.secretForms)
            key = saved
        }
        let owed: [OwedLiveEnd]? = await loadFile(owedEndFile, what: OwedLiveEnd.fileName,
                                                  fix: "an owed Live Activity end is not sent")
        owedEnd = Dictionary((owed ?? []).map { ($0.deviceId, $0) }, uniquingKeysWith: { _, newer in newer })
    }

    /// Loaded, with no time after now, and without the phones silent for `PushBook.staleAfter`
    /// (never the run's phone, nor the last one left; each logged once, as it goes).
    func current() async {
        await ensureLoaded()
        let (next, gone) = book.pruning(at: clock.now(), keeping: runPhone.value)
        guard next != book else { return }
        let saved = Result { try writeBook(next) }
        await adopt(next)
        if case .failure(let error) = saved {
            await log.error("push-tokens.json could not be saved after forgetting a phone: \(error)")
        }
        let days = Int(PushBook.staleAfter / 86_400)
        for device in gone { await log.info("Forgot \(device.label): no registration or command in \(days) days") }
    }

    /// Writes the book as loaded (made current); a failure is logged, and the next write tries again.
    private func saveAfterLoad() async {
        do {
            try writeBook(book)
        } catch {
            await log.warning("push-tokens.json could not be brought up to date after loading it: \(error)")
        }
    }

    private func loadFile<T: Decodable>(_ url: URL, what: String, fix: String) async -> T? {
        do {
            guard let data = try OwnerOnlyFile.read(url) else { return nil }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // The decoding error is not logged: it could quote a token or the key.
            await log.warning("\(what) could not be read; \(fix)")
            return nil
        }
    }

    private func closeClients() async {
        let clients = live.values
        live = [:]
        for client in clients {
            do {
                try await client.shutdown()
            } catch {
                await log.warning("An APNs client did not shut down cleanly: \(type(of: error))")
            }
        }
    }

    /// The same tokens and environment (the registration time aside).
    private static func sameTokens(_ a: PushDevice, _ b: PushDevice) -> Bool {
        a.environment == b.environment && a.scope == b.scope && a.alertToken == b.alertToken
            && a.pushToStartToken == b.pushToStartToken && a.activityTokens == b.activityTokens
            && a.widgetToken == b.widgetToken
    }
}

/// Whose phone the snapshot's `push.target` names.
enum PushAudience: Sendable, Equatable {
    /// Where a run started off the phone would go (no run, or a run not yet given a phone).
    case offPhone
    /// The run's own phone.
    case device(String)
    /// A run whose phone is unknown (an iPhone run from before 0.2.5): no phone is pushed.
    case nobody
}
