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
    /// How long a command waits for iOS to take a notice.
    var scheduleLimit = Duration.seconds(2)

    public init(show: @escaping @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval?) async -> Void,
                remove: @escaping @Sendable () async -> Void, tellsDisarm: @escaping @Sendable () async -> Void = {}) {
        self.show = show; self.remove = remove; self.tellsDisarm = tellsDisarm
    }

    /// Runs `body` as the only Goodnight going, under the notification, and returns what the action
    /// answers. `body` gets a check to ask right before each send: false once another run took over; and
    /// where to say which steps are still open, so that the notification names only those.
    /// `steps`: all of the run's (`GoodnightRuntime.steps`).
    ///
    /// Without a shared folder the run still goes: a Goodnight that doesn't run is worse than two.
    public func covering(_ clock: GoodnightClock, home: String, store: GoodnightRunStore?, steps: [String],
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
        let turns = NoticeTurns()
        // The Arm never waits longer for iOS than `scheduleLimit`: the notice then goes up by itself.
        let opened: @Sendable ([String]) async -> Void = { [id] steps in
            await waitAtMost(scheduleLimit) {
                await turns.take {
                    // Paused by iOS before or while it goes up, another run may have taken over: that one has the notice.
                    let dueAt = clock.now.addingTimeInterval(max(1, Self.delay - clock.age))
                    if let store, let id {
                        do { guard try store.shows(id, open: steps, dueAt: dueAt, now: clock.now) else { return } } catch { Self.log(error) }
                    }
                    await showOpen(steps, dueAt, clock.now)
                    if standing() == false { await handBack(store, now: clock.now) }
                }
            }
        }
        await opened(steps)
        guard standing() != false else { return Self.alreadyRunning }
        let ended = await body({ standing() == true }, { open in
            guard standing() == true else { return }
            await opened(open)
        })
        guard standing() != false else { return ended.summary }     // the notification is the newer run's now
        let answer = Answer(ended.summary)
        await turns.take { [id, kept] in answer.value = await finish(ended, id, kept, clock, home: home, store) }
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
        if let check {
            // Scheduled before it is stored: a reading that settles it always finds it to remove.
            await show(check.notice(), check.noticeAt.timeIntervalSince(clock.now))
        } else if !seen, let notice = result.notice { await show(notice, nil) } else { await remove() }
        if let store, let id {
            do {
                switch try store.end(id, check: check, arm: arm, seenOn: result.arm?.seenOn, untold: untold,
                                     confirmed: result.arm != nil && result.armed, now: clock.now) {
                case .replaced: await handBack(store, now: clock.now)
                case .dropped: if let check { await withdraw(check, now: clock.now) }
                case .stillOn(let check):
                    await tell(check, store, now: clock.now)
                    await tellsDisarm()
                // Disarmed in the last moment: the notice says the other thing.
                case .waits(let kept):
                    if let kept, kept != check { await show(kept.notice(), kept.noticeAt.timeIntervalSince(clock.now)) }
                    if kept?.disarm != nil { await tellsDisarm() }
                }
            } catch { Self.log(error) }
        }
        return result.summary
    }

    /// `result`, with the person's Disarm if the card has confirmed it.
    private func disarmed(_ result: GoodnightResult, _ id: UUID?, _ store: GoodnightRunStore?) -> GoodnightResult {
        guard let store, let id else { return result }
        do { if case .off(let at) = try store.disarm(during: id) { return result.disarmed(at: at) } } catch { Self.log(error) }
        return result
    }

    /// Says now that the alarm is still on. A reading that finds it off just then takes it away again.
    private func tell(_ check: GoodnightArmCheck, _ store: GoodnightRunStore, now: Date) async {
        await show(check.told(now).notice(), nil)
        do {
            let (running, kept) = try store.current()
            if !running, kept == nil { await withdraw(check, now: now) }
        } catch { Self.log(error) }
    }

    /// The notice for a run iOS ends, due just after nothing more can be sent.
    private func showOpen(_ steps: [String], _ dueAt: Date, _ now: Date) async {
        guard let notice = GoodnightNotice.pending(steps) else { return await remove() }
        await show(notice, dueAt.timeIntervalSince(now))
    }

    /// This run's notice went up, or away, over a newer run's: that one gets its own back, or none.
    private func handBack(_ store: GoodnightRunStore?, now: Date) async {
        guard let store else { return }
        do {
            let (running, check) = try store.current()
            // One that has only just begun is about to put its own up.
            if running {
                if let (open, dueAt) = try store.shown() { await showOpen(open, dueAt, now) }
                return
            }
            if let check { await show(check.told(now).notice(), check.noticeAt.timeIntervalSince(now)) } else { await remove() }
        } catch { Self.log(error) }
    }

    /// Any reading of the alarm Hearth makes settles the check: armed as asked, its notice goes, shown
    /// or not; off or in another mode, the notice says so instead.
    public func settle(by reading: HaStateReading?, home: String, store: GoodnightRunStore, now: Date = .now) async {
        do {
            guard let (check, settled) = try store.settle(by: reading, home: home, now: now) else { return }
            switch settled {
            case .notArmed(let words): await show(check.told(now).notice(notArmed: words), nil)
            case .stillOn: await tell(check, store, now: now)
            case .armed, .disarmed, .waiting: await withdraw(check, now: now)
            }
        } catch { Self.log(error) }
    }

    // MARK: - The card's Disarm

    /// The card's Disarm began: a Goodnight's Arm is now watched until it is off. true: this tells how it ends.
    @discardableResult
    func disarmBegan(store: GoodnightRunStore, now: Date) async -> Bool {
        do {
            guard let (check, waits) = try store.disarmBegan(now: now) else { return false }
            if waits { await schedule(check, store, now: now) } else { await waitAtMost(scheduleLimit) { await withdraw(check, now: now) } }
            return waits
        } catch { Self.log(error); return false }
    }

    /// It came within a minute of `arm`: watched from now on, also with that run over. true: this tells how it ends.
    /// `alone`: in place of the Disarm's own check.
    @discardableResult
    func disarmFollows(_ arm: HearthArm, home: String, alone: Bool = false, store: GoodnightRunStore, now: Date) async -> Bool {
        do {
            guard let check = try store.disarmFollows(arm, home: home, alone: alone, now: now) else { return try store.check()?.disarm != nil }
            await schedule(check, store, now: now)
            return true
        } catch { Self.log(error); return false }
    }

    /// A Disarm of its own is on record before anything else: iOS may end Hearth, or a Goodnight that would tell it, at any time.
    func recordDisarm(_ entityID: String, home: String, store: GoodnightRunStore, now: Date) -> GoodnightArmCheck? {
        do { return try store.disarmAlone(entityID, home: home, now: now) } catch { Self.log(error); return nil }
    }

    /// Its notice is with the system before the Disarm is sent, unless iOS takes longer than that may wait.
    /// Taken late, maybe after the Disarm had ended, it is put right by what the record says then.
    func schedule(_ check: GoodnightArmCheck, _ store: GoodnightRunStore, now: Date) async {
        let began = Date()
        await waitAtMost(scheduleLimit) {
            var up = check
            await show(up.notice(), up.noticeAt.timeIntervalSince(now))
            do {
                while true {
                    let (running, kept) = try store.current()
                    guard let kept else {
                        if !running { await withdraw(up, now: now) }
                        return
                    }
                    guard kept.notice() != up.notice() || kept.noticeAt != up.noticeAt else { return }
                    up = kept
                    await show(up.notice(), up.shown ? nil : up.noticeAt.timeIntervalSince(now) - Date().timeIntervalSince(began))
                }
            } catch { Self.log(error) }
        }
    }

    func disarmSent(before: String?, store: GoodnightRunStore, now: Date) {
        do { try store.disarmSent(before: before, now: now) } catch { Self.log(error) }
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
            if let ended { await waitAtMost(scheduleLimit) { await withdraw(ended, now: now) } }
            return .told
        }
        if let ended, let store { await waitAtMost(scheduleLimit) { await tell(ended, store, now: now) }; return .told }
        guard let arm else { return .nobody }
        await waitAtMost(scheduleLimit) { await show((end ?? .asked).notice(target: arm.target), nil) }
        return .told
    }

    /// The Disarm ended while a Goodnight is going, whose end tells it and takes this away. iOS may end that run first,
    /// so it stays scheduled, with what is known now.
    func disarmWaits(_ end: GoodnightDisarm?, store: GoodnightRunStore, now: Date) async {
        do { if let check = try store.disarmWaits(end, now: now) { await schedule(check, store, now: now) } } catch { Self.log(error) }
    }

    /// An Arm from the card began: it has its own answer, so Goodnight stops watching its Arm.
    public func superseded(store: GoodnightRunStore, now: Date = .now) async {
        do { if let check = try store.supersede(now: now) { await withdraw(check, now: now) } } catch { Self.log(error) }
    }

    /// Takes the alarm's notice away; what nobody was told stays told, but isn't news hours later.
    private func withdraw(_ check: GoodnightArmCheck, now: Date) async {
        if let untold = check.told(now).untold { await show(GoodnightNotice(title: GoodnightNotice.didntFinish, body: untold), nil) } else { await remove() }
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

    /// Returns once `work`, or what came in its place meanwhile, is done.
    func take(_ work: @escaping @Sendable () async -> Void) async {
        next = work
        let task = going ?? Task {
            while let work = next { next = nil; await work() }
            going = nil
        }
        going = task
        await task.value
    }
}
