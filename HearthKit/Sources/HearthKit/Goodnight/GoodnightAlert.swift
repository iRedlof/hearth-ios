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

    public init(show: @escaping @Sendable (_ notice: GoodnightNotice, _ after: TimeInterval?) async -> Void,
                remove: @escaping @Sendable () async -> Void) {
        self.show = show; self.remove = remove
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
        // Paused by iOS right here, it may come back after another run took over: that one has the notice.
        guard standing() != false else { return Self.alreadyRunning }
        await showOpen(steps, clock)
        guard standing() != false else { await handBack(store, clock); return Self.alreadyRunning }
        let ended = await body({ standing() == true }, { open in
            guard standing() == true else { return }
            await showOpen(open, clock)
            if standing() == false { await handBack(store, clock) }
        })
        guard standing() != false else { return ended.summary }     // the notification is the newer run's now
        let result = disarmed(ended, id, store)
        let seen = clock.within(Self.seenWithin) && !Task.isCancelled
        let untold = seen ? nil : result.untold
        var check = [.arming, .alreadyArming].contains(result.alarm) ? result.arm.map { GoodnightArmCheck($0, home: home, untold: untold, now: clock.now) } : nil
        // Still arming from the Goodnight before this one: its check goes on.
        if result.alarm == .alreadyArming, var before = kept, before.home == home, !before.shown {
            before.untold = untold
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
                case .dropped: if let check { await withdraw(check) }
                case .stillOn(let check): await tell(check, store)
                // Disarmed in the last moment: the notice says the other thing.
                case .waits(let kept): if let kept, kept != check { await show(kept.notice(), kept.noticeAt.timeIntervalSince(clock.now)) }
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
    private func tell(_ check: GoodnightArmCheck, _ store: GoodnightRunStore) async {
        await show(check.notice(), nil)
        do {
            let (running, now) = try store.current()
            if !running, now == nil { await withdraw(check) }
        } catch { Self.log(error) }
    }

    /// The notice for a run iOS ends, due just after nothing more can be sent.
    private func showOpen(_ steps: [String], _ clock: GoodnightClock) async {
        guard let notice = GoodnightNotice.pending(steps) else { return await remove() }
        await show(notice, max(1, Self.delay - clock.age))
    }

    /// This run's notice went up over a newer run's. One still going replaces it at its end; one that has
    /// ended gets its own back, or none.
    private func handBack(_ store: GoodnightRunStore?, _ clock: GoodnightClock) async {
        guard let store else { return }
        do {
            let (running, check) = try store.current()
            if running { return }
            if let check { await show(check.notice(), check.noticeAt.timeIntervalSince(clock.now)) } else { await remove() }
        } catch { Self.log(error) }
    }

    /// Any reading of the alarm Hearth makes settles the check: armed as asked, its notice goes, shown
    /// or not; off or in another mode, the notice says so instead.
    public func settle(by reading: HaStateReading?, home: String, store: GoodnightRunStore, now: Date = .now) async {
        do {
            guard let (check, settled) = try store.settle(by: reading, home: home, now: now) else { return }
            switch settled {
            case .notArmed(let words): await show(check.notice(notArmed: words), nil)
            case .stillOn: await tell(check, store)
            case .armed, .disarmed, .waiting: await withdraw(check)
            }
        } catch { Self.log(error) }
    }

    /// The card's Disarm began: a Goodnight's Arm is now watched until it is off.
    func disarmBegan(store: GoodnightRunStore, now: Date) async {
        do {
            guard let (check, waits) = try store.disarmBegan(now: now) else { return }
            if waits { await show(check.notice(), check.noticeAt.timeIntervalSince(now)) } else { await withdraw(check) }
        } catch { Self.log(error) }
    }

    /// It came within a minute of `arm`: watched from now on, also with that run over.
    func disarmFollows(_ arm: HearthArm, home: String, store: GoodnightRunStore, now: Date) async {
        do {
            guard let check = try store.disarmFollows(arm, home: home, now: now) else { return }
            await show(check.notice(), check.noticeAt.timeIntervalSince(now))
        } catch { Self.log(error) }
    }

    /// A Disarm no Goodnight tells about: its notification is with the system before it is sent.
    func disarmAlone(_ entityID: String, home: String, store: GoodnightRunStore, now: Date) async {
        do {
            let check = try store.disarmAlone(entityID, home: home, now: now)
            await show(check.notice(), check.noticeAt.timeIntervalSince(now))
        } catch { Self.log(error) }
    }

    func disarmSent(before: String?, store: GoodnightRunStore, now: Date) {
        do { try store.disarmSent(before: before, now: now) } catch { Self.log(error) }
    }

    /// `end` nil: nothing readable says. `arm`: the Arm of Hearth's own it came after; its failure is then told
    /// even with no check waiting.
    func disarmEnded(_ end: GoodnightDisarm?, after arm: HearthArm?, store: GoodnightRunStore?, now: Date) async {
        var (running, check, waits) = (false, GoodnightArmCheck?.none, false)
        if let store { do { (running, check, waits) = try store.disarmEnded(end) } catch { Self.log(error) } }
        if running || waits { return }      // told by that run's end, or by the notice already waiting
        if case .off = end { if let check { await withdraw(check) }; return }
        if let check, let store { return await tell(check, store) }
        if let arm { await show((end ?? .asked).notice(target: arm.target), nil) }
    }

    /// An Arm from the card began: it has its own answer, so Goodnight stops watching its Arm.
    public func superseded(store: GoodnightRunStore, now: Date = .now) async {
        do { if let check = try store.supersede(now: now) { await withdraw(check) } } catch { Self.log(error) }
    }

    /// Takes the alarm's notice away; what nobody was told stays told.
    private func withdraw(_ check: GoodnightArmCheck) async {
        if let untold = check.untold { await show(GoodnightNotice(title: GoodnightNotice.didntFinish, body: untold), nil) } else { await remove() }
    }

    static func log(_ error: Error) {
        #if canImport(os)
        Logger(subsystem: "com.rohit.hearth", category: "Goodnight")
            .error("goodnight store failed: \(error.localizedDescription, privacy: .public)")
        #endif
    }
}
