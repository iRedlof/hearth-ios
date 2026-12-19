import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// Why the gate refused a call without sending it. Thrown by the wrapped transport in a DataDome
/// hold for every call outside its account's one act of the step (`GateAct`), and for every call
/// in the sandbox while production reports a hold. The request never left. Never retried.
public enum GateRefusal: Error, Equatable, Sendable {
    case held(until: Date)
}

/// How a call was let through: whether a hold stood when it went (it was then part of its
/// account's act), and the act it was made in.
struct GatePass: Sendable {
    /// The call's id in the gate (its in-flight entry).
    let id: UInt64
    let heldAtGrant: Bool
    let act: GateAct?
}

/// The one path from this brain to ChargePoint (spec §4): every account's transport is wrapped
/// here. It paces calls brain-wide, serves them in lane order, keeps the brain-wide sign-in cap
/// and spacing, and holds the IP's DataDome breaker. It adds no retries: each wrapped call is sent
/// at most once, and a refusal is thrown to the caller.
///
/// - Lanes: lane 1 never waits behind a lower lane. Lanes 2–4 never take the bucket's last
///   `laneOneReserve` token, and lane 1 is served first; under lane-1 load a waiting lane-2 call
///   gets one token after every `laneTwoTurnAfter` lane-1 calls, so lane 2 is never starved.
/// - A cancelled waiter leaves the queue at once and never reaches ChargePoint.
/// - The breaker, the tries used in a hold, the relayed hold and the sign-in history are saved
///   in gate.json on every change, so a restart cannot reset them.
public actor ChargePointGate {
    private typealias Ticket = CheckedContinuation<GatePass, any Error>

    public nonisolated let policy: GatePolicy
    private let clock: any BrainClock
    private let log: BrainLog?
    private let url: URL?
    private var state: GateBookState
    private var pace: GatePace
    private var queue = GateQueue<Ticket>()
    private var lastWaiterId: UInt64 = 0
    /// Lane-1 calls let through in a row while a lane-2 call waited.
    private var laneOneRun = 0
    private var timer: (deadline: Date, generation: UInt64, task: Task<Void, Never>)?
    private var timerGeneration: UInt64 = 0
    /// When the calls of the last minute started (`GateStatus.callsLastMinute`).
    private var started: [Date] = []
    /// Sign-ins admitted and not yet recorded: account → the stamp's time.
    private var admissions: [AccountId: Date] = [:]
    private var slots: [AccountId: Int] = [:]
    /// The act calls let through and not yet answered: call id → account and act. A block spends
    /// every act on the wire when it lands.
    private var inFlight: [UInt64: (account: AccountId, act: GateAct)] = [:]
    /// Why the last write of gate.json failed (path and errno only), until a later one succeeds.
    /// The gate keeps working from memory meanwhile.
    public private(set) var persistFailure: String?

    public init(policy: GatePolicy, book: GateBook, clock: any BrainClock, log: BrainLog? = nil) {
        let now = clock.now()
        self.policy = policy
        self.clock = clock
        self.log = log
        url = book.url
        state = Self.normalized(book.state, at: now, policy: policy)
        pace = GatePace(policy: policy, now: now)
    }

    // MARK: - Calls

    /// Wraps one account's transport: every call waits for its lane's turn (`GateLane.current`),
    /// and a reply's DataDome 403 trips the breaker for every account. The reply itself, a block
    /// included, is handed back unchanged; a transport error is rethrown as it is.
    public nonisolated func transport(_ base: @escaping CpClient.Transport, account: AccountId) -> CpClient.Transport {
        { [self] request in
            let act = GateAct.current
            // Only a stop act's acknowledgement polls have their own allowance and pacing.
            let pass = try await enter(lane: GateLane.current, account: account, act: act,
                                       ackPoll: act?.kind == .stop && GateCallKind.isStopAck(request),
                                       settleRead: act != nil && GateCallKind.isUserStatus(request))
            // The journal's split of the call's time: its wait for this turn, then the answer.
            GateAdmission.current?.mark(clock.now())
            let reply: (Data, HTTPURLResponse)
            do {
                reply = try await base(request)
            } catch {
                await landed(pass)
                throw error
            }
            let blocked = GateDataDome.isBlock(request: request, data: reply.0, response: reply.1)
            // F-87b: a join's or leave's own 2xx challenge leaves its act ONE settling read.
            await settle(pass, account: account, blocked: blocked,
                         grantsSettle: blocked && (200..<300).contains(reply.1.statusCode)
                             && GateCallKind.isJoinOrLeave(request))
            return reply
        }
    }

    /// The calls waiting for their turn.
    var waitingCount: Int { queue.count }

    /// Waits for `lane`'s turn, or throws `GateRefusal` (held) or `CancellationError`. In a hold,
    /// a stop act's acknowledgement poll that may go waits out its spacing (`holdAckPollSpacing`);
    /// one that may not (spent act, window over, allowance used) is refused at once.
    private func enter(lane: GateLane, account: AccountId, act: GateAct?, ackPoll: Bool,
                       settleRead: Bool = false) async throws -> GatePass {
        try Task.checkCancellation()
        var now = clock.now()
        state = Self.normalized(state, at: now, policy: policy)
        if let until = refusal(account: account, act: act, ackPoll: ackPoll, settleRead: settleRead, at: now) {
            throw GateRefusal.held(until: until)
        }
        while ackPoll, let act, let ready = ackPollReadyAt(account: account, act: act, at: now) {
            try await clock.sleep(until: ready)
            now = clock.now()
            state = Self.normalized(state, at: now, policy: policy)
            if let until = refusal(account: account, act: act, ackPoll: ackPoll, at: now) {
                throw GateRefusal.held(until: until)
            }
        }
        lastWaiterId &+= 1
        let id = lastWaiterId
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (ticket: Ticket) in
                guard !Task.isCancelled else { return ticket.resume(throwing: CancellationError()) }
                queue.append(.init(id: id, lane: lane, account: account, act: act, ackPoll: ackPoll,
                                   settleRead: settleRead, ticket: ticket))
                pump()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let entry = queue.remove(id) else { return }
        entry.ticket.resume(throwing: CancellationError())
        pump()
    }

    /// Refuses the waiters a hold now covers, then lets through every call whose turn and token
    /// have come. If one must wait for a token, sets the timer for it.
    private func pump() {
        let now = clock.now()
        pace.refill(at: now)
        refuseHeld(at: now)
        while let pick = queue.next(laneTwoTurn: laneOneRun >= policy.laneTwoTurnAfter) {
            let entry = pick.entry
            // An earlier grant in this pass may have used up an act's calls.
            if let until = refusal(account: entry.account, act: entry.act, ackPoll: entry.ackPoll,
                                   settleRead: entry.settleRead, at: now) {
                _ = queue.remove(entry.id)
                entry.ticket.resume(throwing: GateRefusal.held(until: until))
                continue
            }
            let needed = entry.lane == .offerWindow || pick.isTurn ? 1.0 : 1.0 + Double(policy.laneOneReserve)
            guard pace.has(needed) else { return schedule(at: pace.readyAt(needed)) }
            _ = queue.remove(entry.id)
            grant(entry, at: now)
        }
        cancelTimer()
    }

    /// Refuses every waiter a hold now covers.
    private func refuseHeld(at now: Date) {
        let refused = queue.removeAll {
            refusal(account: $0.account, act: $0.act, ackPoll: $0.ackPoll, settleRead: $0.settleRead, at: now) != nil
        }
        for entry in refused {
            let until = refusal(account: entry.account, act: entry.act, ackPoll: entry.ackPoll,
                                settleRead: entry.settleRead, at: now) ?? now
            entry.ticket.resume(throwing: GateRefusal.held(until: until))
        }
    }

    private func grant(_ entry: GateQueue<Ticket>.Entry, at now: Date) {
        pace.take()
        started = started.filter { $0 > now - GatePolicy.callWindow } + [now]
        laneOneRun = entry.lane == .offerWindow && queue.contains(.joinLeave) ? laneOneRun + 1 : 0
        // In a hold only an act's calls are let through: count this one against it.
        let hold = Self.activeHold(state, at: now, role: policy.role)
        if let hold, let act = entry.act {
            state.tries.use(entry.account, act: act, ackPoll: entry.ackPoll, settleRead: entry.settleRead,
                            holdStart: hold.start, at: now)
        }
        if let act = entry.act { inFlight[entry.id] = (entry.account, act) }
        entry.ticket.resume(returning: GatePass(id: entry.id, heldAtGrant: hold != nil, act: entry.act))
        if hold != nil { persist() }
    }

    /// A call let through got no reply (a transport error or cancellation): it is off the wire.
    private func landed(_ pass: GatePass) {
        inFlight[pass.id] = nil
    }

    /// A reply came back: a block trips the breaker (and spends a try); any other reply to a call
    /// let through outside a hold ends the run of blocks.
    private func settle(_ pass: GatePass, account: AccountId, blocked: Bool, grantsSettle: Bool = false) {
        inFlight[pass.id] = nil
        let now = clock.now()
        state = Self.normalized(state, at: now, policy: policy)
        guard blocked else {
            if !pass.heldAtGrant, Self.activeHold(state, at: now, role: policy.role) == nil,
               state.breaker.cleared(at: now) {
                persist()
            }
            return
        }
        let stepped = state.breaker.blocked(at: now, ladder: policy.holdLadder)
        // After the breaker, so each spent act lands inside the hold this block started: the
        // blocked call's own act (even one that began before the hold), and every act on the wire.
        if let act = pass.act { state.tries.spend(account, act: act, at: now, settleGrant: grantsSettle) }
        for other in inFlight.values { state.tries.spend(other.account, act: other.act, at: now) }
        persist()
        if stepped, let log, let until = state.breaker.until {
            let minutes = Int(until.timeIntervalSince(now) / 60)
            Task { await log.warning("Gate: DataDome blocked a call; background reads and sign-ins held \(minutes) min for every account") }
        }
        pump()
    }

    /// When a call of `account` (inside `act`, if any; a stop acknowledgement poll when `ackPoll`)
    /// is refused until; nil when it may go. Outside a hold every call may go. In a hold only the
    /// account's one act of the step does, whatever its lanes; in the sandbox under a relayed
    /// production hold, nothing does.
    private func refusal(account: AccountId, act: GateAct?, ackPoll: Bool, settleRead: Bool = false,
                         at now: Date) -> Date? {
        guard let hold = Self.activeHold(state, at: now, role: policy.role) else { return nil }
        if let stop = sandboxStop(at: now) { return act == nil ? hold.until : stop }
        return state.tries.allows(account, act: act, ackPoll: ackPoll, settleRead: settleRead, holdStart: hold.start,
                                  at: now, limits: actLimits) ? nil : hold.until
    }

    /// In a hold: when the act's next acknowledgement poll may go (nil: now, or no hold).
    private func ackPollReadyAt(account: AccountId, act: GateAct, at now: Date) -> Date? {
        guard let hold = Self.activeHold(state, at: now, role: policy.role) else { return nil }
        return state.tries.ackPollReadyAt(account, act: act, holdStart: hold.start, at: now,
                                          spacing: policy.holdAckPollSpacing)
    }

    private var actLimits: HoldTries.Limits {
        HoldTries.Limits(calls: policy.holdActCalls, window: policy.holdActWindow, ackPolls: policy.holdAckPolls,
                         ackPollSpacing: policy.holdAckPollSpacing)
    }

    /// In the sandbox, a relayed production hold stops every lane (spec §3): until when.
    private func sandboxStop(at now: Date) -> Date? {
        guard policy.role == .sandbox, let relayed = state.relayed, relayed.hold.source == .production,
              relayed.hold.until > now else { return nil }
        return relayed.hold.until
    }

    // MARK: - Timer

    private func schedule(at deadline: Date) {
        if let timer, timer.deadline <= deadline { return }  // an earlier timer re-pumps and resets it
        timer?.task.cancel()
        timerGeneration &+= 1
        let generation = timerGeneration
        let clock = clock
        let task = Task { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            await self?.timerFired(generation)
        }
        timer = (deadline, generation, task)
    }

    private func timerFired(_ generation: UInt64) {
        guard timer?.generation == generation else { return }
        timer = nil
        pump()
    }

    private func cancelTimer() {
        timer?.task.cancel()
        timer = nil
    }

    // MARK: - Holds

    /// The relayed hold from the other instance (M3, `PUT /v1/ip-hold`). An echo of this
    /// instance's own hold is ignored; a relay never shortens a hold and never holds longer than
    /// the top step from now. A relay that ends at least one ladder step later than the one kept
    /// is a new step over there: its acts count from now. A smaller move (the 2 h cap sliding
    /// with the clock) only extends the hold.
    public func applyRelayedHold(_ hold: IpHold) {
        let now = clock.now()
        state = Self.normalized(state, at: now, policy: policy)
        guard hold.source != policy.role, hold.until > now else { return }
        let until = min(hold.until, now + policy.longestHold)
        let previous = state.relayed
        if let previous, previous.hold.until >= until { return }
        let stepUp = previous.map { until.timeIntervalSince($0.hold.until) >= policy.holdLadder[0] } ?? true
        state.relayed = RelayedHold(hold: IpHold(until: until, cause: hold.cause, source: hold.source),
                                    since: stepUp ? now : previous?.since ?? now)
        persist()
        pump()
    }

    /// The hold to export as `GET /v1/brain` `ipHold`: this instance's OWN hold whenever its
    /// breaker holds (`source` = this role, even when a relayed hold ends later), so the
    /// integration relays it to the other instance; otherwise the relayed hold (`source` = the
    /// other role, which the integration never relays back); nil when neither. The relay is
    /// loop-free because an instance only ever exports a hold with its own `source` while its own
    /// breaker holds.
    public var ipHold: IpHold? {
        let now = clock.now()
        let current = Self.normalized(state, at: now, policy: policy)
        if current.breaker.holds(at: now), let until = current.breaker.until {
            return IpHold(until: until, cause: IpHold.dataDome, source: policy.role)
        }
        return current.relayed.map(\.hold).flatMap { $0.until > now ? $0 : nil }
    }

    /// When the IP is held until, own or relayed, whichever ends later (for display); nil when free.
    public var heldUntil: Date? {
        let now = clock.now()
        return Self.activeHold(Self.normalized(state, at: now, policy: policy), at: now, role: policy.role)?.until
    }

    public var status: GateStatus {
        let now = clock.now()
        let current = Self.normalized(state, at: now, policy: policy)
        return GateStatus(callsLastMinute: started.filter { $0 > now - GatePolicy.callWindow && $0 <= now }.count,
                          signInsThisHour: current.signIns.count(at: now, window: GatePolicy.signInWindow),
                          signInCap: policy.signInsPerHour)
    }

    // MARK: - Sign-ins

    /// Before a password sign-in: nil = go; otherwise when the next one may try. `background`:
    /// not asked for by a person or an act (held in any hold, for every account). Otherwise, in a
    /// hold, it goes only inside its account's one act of the step (`GateAct.current`, e.g. the
    /// re-sign-in an accept needs, or `.signInNow`). A sign-in in lane 1 (`GateLane.current`)
    /// may skip the spacing, never the cap. Nil admits it and counts it at once (so two accounts
    /// asking together cannot both pass); `recordSignIn` then moves that stamp to the real start.
    public func admitSignIn(account: AccountId, background: Bool) -> Date? {
        let now = clock.now()
        state = Self.normalized(state, at: now, policy: policy)
        if let until = refusal(account: account, act: background ? nil : GateAct.current, ackPoll: false, at: now) {
            return until
        }
        if let held = state.signInHold, now < held { return held }
        if let admitted = admissions[account], now >= admitted, now < admitted + GatePolicy.admissionLife { return nil }
        if let free = capFreeAt(now, state.signIns) { return free }
        if GateLane.current != .offerWindow, let spaced = state.signIns.spacedUntil(spacing: policy.signInSpacing),
           now < spaced {
            return spaced
        }
        state.signIns.add(account, at: now, now: now)
        admissions[account] = now
        persist()
        return nil
    }

    /// What `admitSignIn` would answer now, without reserving or counting anything (QA-45: asked
    /// before a stale session's one sign-in is spent). Any IP hold refuses it, whatever the act.
    public func peekSignIn(account: AccountId, background: Bool) -> Date? {
        let now = clock.now()
        let current = Self.normalized(state, at: now, policy: policy)
        if let hold = Self.activeHold(current, at: now, role: policy.role) { return hold.until }
        if let held = current.signInHold, now < held { return held }
        if let admitted = admissions[account], now >= admitted, now < admitted + GatePolicy.admissionLife { return nil }
        if let free = capFreeAt(now, current.signIns) { return free }
        if GateLane.current != .offerWindow, let spaced = current.signIns.spacedUntil(spacing: policy.signInSpacing),
           now < spaced {
            return spaced
        }
        return nil
    }

    /// A password sign-in started at `at` (counts toward the brain-wide caps).
    public func recordSignIn(account: AccountId, at: Date) {
        let now = clock.now()
        state = Self.normalized(state, at: now, policy: policy)
        let moved = admissions.removeValue(forKey: account)
            .map { state.signIns.move(account, from: $0, to: at, now: now) } ?? false
        if !moved { state.signIns.add(account, at: at, now: now) }
        persist()
    }

    private func capFreeAt(_ now: Date, _ signIns: GateSignIns) -> Date? {
        let hour = signIns.freeAt(at: now, window: GatePolicy.signInWindow, cap: policy.signInsPerHour)
        let day = policy.sandboxSignInsPerDay.flatMap {
            signIns.freeAt(at: now, window: GatePolicy.dayWindow, cap: $0)
        }
        return [hour, day].compactMap { $0 }.max()
    }

    // MARK: - Stagger

    /// The offset of `account`'s periodic reads: slot × period ÷ `staggerSlots`. An account keeps
    /// its slot until `forget(account:)`; a new one takes the lowest free slot.
    public func staggerOffset(account: AccountId, period: TimeInterval) -> TimeInterval {
        let slot = slots[account] ?? assignSlot(account)
        return Double(slot) * period / Double(policy.staggerSlots)
    }

    /// The account was removed: frees its stagger slot and drops its try. Its sign-ins still
    /// count brain-wide (they came from this IP).
    public func forget(account: AccountId) {
        slots[account] = nil
        admissions[account] = nil
        state.tries.forget(account)
        persist()
    }

    private func assignSlot(_ account: AccountId) -> Int {
        let taken = Set(slots.values)
        let slot = (0..<policy.staggerSlots).first { !taken.contains($0) } ?? slots.count % policy.staggerSlots
        slots[account] = slot
        return slot
    }

    // MARK: - State

    private func persist() {
        guard let url else { return }
        do {
            try GateBook.write(state, to: url)
            persistFailure = nil
        } catch {
            let reason = "\(error)"
            persistFailure = reason
            if let log { Task { await log.error("Gate: gate.json could not be saved (\(reason)); state kept in memory") } }
        }
    }

    /// A hold in force: when it ends and when it started (its tries count from then).
    struct ActiveHold: Equatable {
        let until: Date
        let start: Date
    }

    /// The own or relayed hold in force at `now`, whichever ends later.
    static func activeHold(_ state: GateBookState, at now: Date, role: BrainRole) -> ActiveHold? {
        var holds: [ActiveHold] = []
        if state.breaker.holds(at: now), let until = state.breaker.until, let start = state.breaker.startedAt {
            holds.append(ActiveHold(until: until, start: start))
        }
        if let relayed = state.relayed, relayed.hold.until > now, relayed.hold.source != role {
            holds.append(ActiveHold(until: relayed.hold.until, start: relayed.since))
        }
        return holds.max { $0.until < $1.until }
    }

    /// `state` on the clock at `now`: the hold pulled in to its length, stale sign-ins and tries
    /// forgotten, an ended relay dropped.
    static func normalized(_ state: GateBookState, at now: Date, policy: GatePolicy) -> GateBookState {
        var next = state
        next.breaker.normalize(at: now)
        next.signIns.normalize(at: now, keep: policy.longestSignInWindow)
        if let relayed = next.relayed {
            next.relayed = relayed.hold.until > now
                ? RelayedHold(hold: IpHold(until: min(relayed.hold.until, now + policy.longestHold),
                                           cause: relayed.hold.cause, source: relayed.hold.source),
                              since: min(relayed.since, now))
                : nil
        }
        next.tries.prune(holdStart: activeHold(next, at: now, role: policy.role)?.start)
        next.signInHold = next.signInHold.flatMap { $0 > now ? min($0, now + GatePolicy.signInWindow) : nil }
        return next
    }
}
