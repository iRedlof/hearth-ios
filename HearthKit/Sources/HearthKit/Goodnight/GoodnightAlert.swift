import Foundation
#if canImport(os)
import os
#endif

/// The one notification of a Goodnight run whose result nobody saw (F-61b). It is scheduled with the
/// system before anything is sent, so it comes even if iOS ends the run. One id throughout: a run
/// never has two, and an alarm still arming at its end takes it over (`GoodnightArmCheck`). With notifications off the run is the same; only its own answer says how it went.
public struct GoodnightAlert: Sendable {
    /// "safety-": it shows with Hearth in the foreground too (`houseSafetyAlertPresentsInForeground`).
    public static let id = "safety-goodnight"
    /// For a Disarm from the card that no Goodnight tells about (QA-224): beside Goodnight's, which may say
    /// what the doors didn't do.
    public static let disarmID = "safety-disarm"
    public static let title = "Goodnight"
    public static let alreadyRunning = "Goodnight is already running."
    /// The run before this one gave a sign of life less than 30 s ago (`GoodnightRunStore`). iOS may have ended it since.
    public static let mayBeRunning = "Goodnight may still be running. Try again in 30 seconds."
    /// Just after nothing more can be sent.
    public static let delay: TimeInterval = GoodnightClock.runLimit + 10
    /// A run that ends later than this may have lost its answer: iOS gives an action 30 s in the
    /// background. Both the answer and the notification is fine; neither isn't.
    public static let seenWithin: TimeInterval = 30

    /// Shows it after so many seconds (nil: now), in place of the one before.
    let show: @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval?) async -> Void
    /// Takes it away, shown or not.
    let remove: @Sendable () async -> Void
    /// A run's end tells the person's Disarm from here on: the Disarm's own notification goes.
    let tellsDisarm: @Sendable () async -> Void
    let later: Later
    /// How long a command waits for iOS to take a notice.
    var scheduleLimit = Duration.seconds(2)
    /// The phone's clock, only for how long iOS took with a notice (it may pause Hearth meanwhile).
    var wall: @Sendable () -> Date = { Date() }

    public init(show: @escaping @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval?) async -> Void,
                remove: @escaping @Sendable () async -> Void, tellsDisarm: @escaping @Sendable () async -> Void = {}, later: Later? = nil) {
        self.show = show; self.remove = remove; self.tellsDisarm = tellsDisarm
        self.later = later ?? Later(denied: { false }, clearShown: {}, cancel: {}, add: { await show($0, $1) })
    }

    /// The steps of a notice for later, so that the record can be asked in between (QA-443).
    public struct Later: Sendable {
        /// iOS clearly says that Hearth may show none.
        let denied: @Sendable () async -> Bool
        /// Takes away one that is showing. This and `cancel` only ask iOS and don't wait: the record is locked meanwhile.
        let clearShown: @Sendable () -> Void
        /// Takes away one still to come; one that is showing stays.
        let cancel: @Sendable () -> Void
        /// Returns once iOS has it. It takes nothing away that is showing.
        let add: @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval) async -> Void
        /// Shows one at once and returns once iOS has it. false: it hasn't. One still to come waits on (QA-478). nil: as `show`.
        let now: (@Sendable (_ notice: GoodnightNotice) async -> Bool)?

        public init(denied: @escaping @Sendable () async -> Bool, clearShown: @escaping @Sendable () -> Void, cancel: @escaping @Sendable () -> Void,
                    add: @escaping @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval) async -> Void,
                    now: (@Sendable (_ notice: GoodnightNotice) async -> Bool)? = nil) {
            self.denied = denied; self.clearShown = clearShown; self.cancel = cancel; self.add = add; self.now = now
        }
    }
    /// This close to its time, one for later may be showing already.
    static let mayShowWithin: TimeInterval = 5

    /// Runs `body` as the only Goodnight going, under the notification, and returns what the action
    /// answers. `body` gets a check to ask right before each send: false once another run took over; and
    /// where to say which steps are still open, so that the notification names only those.
    /// `steps`: all of the run's (`GoodnightRuntime.steps`). `waits`: what the run's other notices wait on too.
    ///
    /// Without a shared folder the run still goes: a Goodnight that doesn't run is worse than two.
    public func covering(_ clock: GoodnightClock, home: String, store: GoodnightRunStore?, steps: [String], waits: NoticeWaits? = nil,
                         _ body: (_ ours: @escaping @Sendable () -> Bool, _ open: @escaping @Sendable ([String]) async -> Void) async -> GoodnightResult) async -> String {
        var id: UUID?
        var kept: GoodnightArmCheck?
        if let store {
            do {
                guard let begun = try store.begin(now: clock.now) else { return Self.mayBeRunning }
                (id, kept) = begun
            } catch { Self.log(error) }
        }
        // nil: the shared file can't be read, so another run may have taken over. Nothing more is sent.
        let standing: @Sendable () -> Bool? = { [id] in
            guard let store, let id else { return true }
            do { return try store.heard(id, now: clock.now) } catch { Self.log(error); return nil }
        }
        let turns = NoticeTurns(), waits = waits ?? NoticeWaits(scheduleLimit)
        // The run never waits longer for iOS than `waits` has: the notice then goes up by itself, in its turn.
        let opened: @Sendable ([String]) async -> Void = { [id] steps in
            let taken = await turns.put {
                // Paused by iOS before or while it goes up, another run may have taken over: that one has the notice.
                let dueAt = clock.now.addingTimeInterval(max(1, Self.delay - clock.age))
                if let store, let id {
                    do { guard try store.shows(id, open: steps, dueAt: dueAt, now: clock.now) else { return } } catch { Self.log(error) }
                }
                await showOpen(steps, dueAt, clock.now)
                if let store, standing() == false { await putUp(store, now: clock.now) }
            }
            await waits.wait { await taken.value }
        }
        await opened(steps)
        guard standing() != false else { return Self.alreadyRunning }
        let ended = await body({ standing() == true }, { open in
            guard standing() == true else { return }
            await opened(open)
        })
        guard standing() != false else { return ended.summary }     // the notification is the newer run's now
        let answer = Answer(ended.summary)
        await turns.put { [id, kept] in answer.value = await finish(ended, id, kept, clock, home: home, store) }.value
        return answer.value
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String
        init(_ value: String) { stored = value }
        var value: String {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// The run's end: its notice becomes what is still to be told. Returns what the action answers.
    private func finish(_ ended: GoodnightResult, _ id: UUID?, _ kept: GoodnightArmCheck?, _ clock: GoodnightClock, home: String,
                        _ store: GoodnightRunStore?) async -> String {
        let result = disarmed(ended, id, store)
        let seen = clock.within(Self.seenWithin) && !Task.isCancelled
        let untold = seen ? nil : result.untold
        var check = [.arming, .alreadyArming].contains(result.alarm) ? result.arm.map { GoodnightArmCheck($0, home: home, untold: untold, now: clock.now) } : nil
        // Still arming from the Goodnight before this one: its check goes on.
        if result.alarm == .alreadyArming, var before = kept, before.home == home, !before.shown {
            before.untold = untold
            before.untoldAt = untold == nil ? nil : clock.now
            check = before
        }
        let arm = result.arm.map { GoodnightArmCheck($0, home: home, untold: untold, now: clock.now) }
        // The person's Disarm of this run's Arm is still going: told if it fails, also if iOS ends Hearth now.
        if let store, let id, let arm {
            do {
                if let disarm = try store.disarm(during: id), disarm.isGoing { check = (check ?? arm).disarming(disarm, now: clock.now) }
            } catch { Self.log(error) }
        }
        let left = check == nil && !seen ? result.notice : nil
        var told = false
        if let check {
            // Scheduled before it is stored: a reading that settles it always finds it to remove.
            await show(check.notice(), check.noticeAt.timeIntervalSince(clock.now))
        } else if let left { told = await showNow(left) } else { await remove() }
        if let store, let id {
            do {
                switch try store.end(id, check: check, arm: arm, seenOn: result.arm?.seenOn, untold: untold, left: left,
                                     confirmed: result.arm != nil && result.armed, now: clock.now) {
                case .replaced: await putUp(store, now: clock.now)
                case .dropped: if check != nil { await putUp(store, now: clock.now) }
                case .stillOn:
                    await putUp(store, now: clock.now)
                    await tellsDisarm()
                // Disarmed in the last moment: the notice says the other thing.
                case .waits(let kept):
                    if let kept, kept != check { await putUp(store, now: clock.now) }
                    if kept?.disarm != nil { await tellsDisarm() }
                }
            } catch { Self.log(error) }
            // Only now does the record say that the run is over and nothing more is to come.
            if told { takeBackLater(store, now: clock.now) }
        }
        return result.summary
    }

    /// `result`, with the person's Disarm if the card has confirmed it, or if it left after this run's Arm and a later reading of
    /// the run's found the alarm off: the card may be a moment behind.
    private func disarmed(_ result: GoodnightResult, _ id: UUID?, _ store: GoodnightRunStore?) -> GoodnightResult {
        guard let store, let id else { return result }
        do {
            switch try store.disarm(during: id) {
            case .off(let at): return result.disarmed(at: at)
            // Without a reading from before it, it never left (`GoodnightRunStore.neverSent`): the card reads before it sends.
            case .sent(let at, _?):
                guard result.alarm == .armedOther(GoodnightResult.isNotArmed), let arm = result.arm, let off = arm.seenOff,
                      arm.sentAt < at, at < off else { return result }
                return result.disarmed(at: off)
            case .sent, .asked, .on, nil: return result
            }
        } catch { Self.log(error) }
        return result
    }

    /// The notice for a run iOS ends, due just after nothing more can be sent.
    private func showOpen(_ steps: [String], _ dueAt: Date, _ now: Date) async {
        guard let notice = GoodnightNotice.pending(steps) else { return await remove() }
        await show(notice, dueAt.timeIntervalSince(now))
    }

    /// Makes the notification what the record says, and again if that changed while iOS took it: a Goodnight that began, or
    /// also ended, meanwhile never loses its own to an older run or check (QA-225). If iOS paused Hearth for hours meanwhile,
    /// what changed then isn't news any more and isn't told now.
    private func putUp(_ store: GoodnightRunStore, now start: Date) async {
        let current = clock(from: start)
        do {
            var now = start
            var up = try store.up(now: now)
            while true {
                switch up {
                case .run(let open, let dueAt): await showOpen(open, dueAt, current())
                case .begun: return
                case .waits(let notice, let at):
                    if at > current() {
                        guard try await putLater(notice, at: at, store, now: now, current) else { return }
                    } else { await tell(notice, store, current) }
                case .left(let left): await tell(left.notice, store, current)
                case .nothing: await remove()
                }
                // Time alone changes nothing: a notice nobody has seen yet stays.
                guard try store.up(now: now) != up else { return }
                now = current()
                up = try store.up(now: now)
            }
        } catch { Self.log(error) }
    }

    /// Shows the last word at once. The one still to come goes only after iOS has it: if iOS refuses it or ends Hearth first, that one
    /// still comes. One too many is better than none (QA-478).
    private func tell(_ notice: GoodnightNotice, _ store: GoodnightRunStore?, _ current: @Sendable () -> Date) async {
        if await showNow(notice), let store { takeBackLater(store, now: current()) }
    }

    /// false: iOS doesn't have it.
    private func showNow(_ notice: GoodnightNotice) async -> Bool {
        if let now = later.now { return await now(notice) }
        await show(notice, nil)
        return true
    }

    /// iOS leaves one still to come waiting when another is shown. A newer Disarm's or Goodnight's has the same id, and stays.
    private func takeBackLater(_ store: GoodnightRunStore, now: Date) {
        do { try store.ifNoneIsDue(now: now) { later.cancel() } } catch { Self.log(error) }
    }

    private func clock(from start: Date) -> @Sendable () -> Date {
        let began = wall()
        return { [wall] in start.addingTimeInterval(max(0, wall().timeIntervalSince(began))) }
    }

    /// Hands iOS a notice for later, but only while the record still waits for it, and takes it back if that ended before iOS had
    /// it (QA-443). Whoever changes the record puts up its own notice after that, so nothing is shown again here. The question and
    /// what is taken away go together under the record's lock: a newer Disarm's notice, with the same id, comes after them.
    /// A record that can't be read takes nothing away. true: what the record says now has to be put up.
    private func putLater(_ notice: GoodnightNotice, at: Date, _ store: GoodnightRunStore, now: Date, _ current: @Sendable () -> Date) async throws -> Bool {
        let mine = GoodnightRunStore.Up.waits(notice, at: at)
        let denied = await later.denied()      // may take a moment, so before the lock
        do {
            let waits = try store.whileUp(now: now) { up in
                guard up == mine else { return false }
                if denied { later.cancel() }     // an older one must not come once notifications are allowed again
                later.clearShown()
                return true
            }
            guard waits, !denied else { return false }
        } catch {
            Self.log(error)
            guard !denied else { return false }
        }
        await later.add(notice, at.timeIntervalSince(current()))
        return try store.whileUp(now: now) { up in
            if up == mine { return false }
            switch up {
            case .left, .nothing:
                // iOS paused Hearth until its time: it may be showing, and only another one or `remove` takes that away.
                guard at.timeIntervalSince(current()) > Self.mayShowWithin else { return true }
                later.cancel()
                return false
            case .run, .begun, .waits: return true
            }
        }
    }

    /// Any reading of the alarm Hearth makes settles the check: armed as asked, its notice goes, shown
    /// or not; off or in another mode, the notice says so instead.
    public func settle(by reading: HaStateReading?, home: String, store: GoodnightRunStore, now: Date = .now) async {
        do {
            if try store.settle(by: reading, home: home, now: now) != nil { await putUp(store, now: now) }
        } catch { Self.log(error) }
    }

    // MARK: - The card's Disarm

    /// What a step of the card's Disarm put on record. The notification follows with `show`, apart: iOS can be slow to take it.
    struct Recorded: Sendable {
        /// This tells how the Disarm ends.
        var tells = false
        var show: @Sendable () async -> Void = {}
    }

    /// The card's Disarm began: a Goodnight's Arm is now watched until it is off.
    func disarmBegan(store: GoodnightRunStore, now: Date) -> Recorded {
        do {
            guard let (check, waits) = try store.disarmBegan(now: now) else { return Recorded() }
            return Recorded(tells: waits) {
                if waits { await schedule(check, store, now: now) } else { await waitAtMost(scheduleLimit) { await putUp(store, now: now) } }
            }
        } catch { Self.log(error); return Recorded() }
    }

    /// It came within a minute of `arm`: watched from now on, also with that run over.
    /// `alone`: in place of the Disarm's own check.
    /// `hasOwn`: the Disarm has a check of its own, which tells it beside a door that Goodnight's notification still tells.
    func disarmFollows(_ arm: HearthArm, home: String, alone: Bool = false, hasOwn: Bool = false, store: GoodnightRunStore, now: Date) -> Recorded {
        do {
            guard let check = try store.disarmFollows(arm, home: home, alone: alone, hasOwn: hasOwn, now: now) else { return Recorded(tells: try store.check()?.disarm != nil) }
            return Recorded(tells: true) { await schedule(check, store, now: now) }
        } catch { Self.log(error); return Recorded() }
    }

    /// A Disarm of its own is on record before anything else: iOS may end Hearth, or a Goodnight that would tell it, at any time.
    func recordDisarm(_ entityID: String, home: String, store: GoodnightRunStore, now: Date) -> GoodnightArmCheck? {
        do { return try store.disarmAlone(entityID, home: home, now: now) } catch { Self.log(error); return nil }
    }

    /// Hands its notice to iOS and waits for that, `scheduleLimit` at most. The Disarm itself doesn't wait for it (QA-398).
    /// Late, maybe after the Disarm had ended, it isn't handed over any more, or is put right by what the record says then.
    func schedule(_ check: GoodnightArmCheck, _ store: GoodnightRunStore, now: Date) async {
        await waitAtMost(scheduleLimit) {
            do {
                if try await putLater(check.told(now).notice(), at: check.noticeAt, store, now: now, clock(from: now)) { await putUp(store, now: now) }
            } catch { Self.log(error) }
        }
    }

    func disarmSent(before: String?, store: GoodnightRunStore, now: Date) {
        do { try store.disarmSent(before: before, now: now) } catch { Self.log(error) }
    }

    /// How it ended, for the Goodnight that is going. Its notification follows with `disarmEnded`.
    func disarmRead(_ end: GoodnightDisarm, store: GoodnightRunStore) {
        do { try store.disarmRead(end) } catch { Self.log(error) }
    }

    enum Teller { case told, runGoing, nobody }

    /// `end` nil: nothing readable says. `arm`: the Arm of Hearth's own it came after; its failure is then told even with
    /// no check waiting. `runGoing`: a Goodnight's end should tell it, if iOS lets it get there.
    @discardableResult
    func disarmEnded(_ end: GoodnightDisarm?, after arm: HearthArm?, store: GoodnightRunStore?, now: Date) async -> Teller {
        var (running, check, waits) = (false, GoodnightArmCheck?.none, false)
        if let store { do { (running, check, waits) = try store.disarmEnded(end, now: now) } catch { Self.log(error) } }
        if running { return .runGoing }
        if waits { return .told }      // by the notice already waiting
        let ended = check
        if case .off = end {
            if ended != nil, let store { await waitAtMost(scheduleLimit) { await putUp(store, now: now) } }
            return .told
        }
        if ended != nil, let store { await waitAtMost(scheduleLimit) { await putUp(store, now: now) }; return .told }
        guard let arm else { return .nobody }
        // One that began since has its own notice up: that stays.
        if let store { do { if try store.isGoing(now: now) { return .nobody } } catch { Self.log(error) } }
        await waitAtMost(scheduleLimit) { await tell((end ?? .asked).notice(target: arm.target), store, clock(from: now)) }
        return .told
    }

    /// The Disarm ended while a Goodnight is going, whose end tells it and takes this away. iOS may end that run first,
    /// so it stays scheduled, with what is known now.
    func disarmWaits(_ end: GoodnightDisarm?, store: GoodnightRunStore, now: Date) async {
        do { if let check = try store.disarmWaits(end, now: now) { await schedule(check, store, now: now) } } catch { Self.log(error) }
    }

    /// An Arm from the card began: it has its own answer, so Goodnight stops watching its Arm.
    /// `waits`: a Goodnight's, whose Arm it is.
    public func superseded(store: GoodnightRunStore, now: Date = .now, waits: NoticeWaits? = nil) async {
        await superseded(nil, store: store, now: now, waits: waits)
    }

    /// `only`: that check, unless another has come in its place.
    func superseded(_ only: GoodnightArmCheck?, store: GoodnightRunStore, now: Date, waits: NoticeWaits? = nil) async {
        do {
            if try store.supersede(only, now: now) != nil { await (waits ?? NoticeWaits(scheduleLimit)).wait { await putUp(store, now: now) } }
        } catch { Self.log(error) }
    }

    static func log(_ error: Error) {
        #if canImport(os)
        Logger(subsystem: "com.rohit.hearth", category: "Goodnight")
            .error("goodnight store failed: \(error.localizedDescription, privacy: .public)")
        #endif
    }
}

/// One notice at a time goes to iOS: one it takes late is followed by the newest, never the other way round.
private actor NoticeTurns {
    private var next: (@Sendable () async -> Void)?
    private var going: Task<Void, Never>?

    /// `work` has its turn once this returns. What it returns ends once `work`, or what came in its place meanwhile, is done.
    func put(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        next = work
        let task = going ?? Task {
            while let work = next { next = nil; await work() }
            going = nil
        }
        going = task
        return task
    }
}
