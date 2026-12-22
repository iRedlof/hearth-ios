import Foundation
import HearthCore

/// The owner commands, by their wire names (`StoreVocabulary.postable`, ha-dashboard's
/// `CommandKind`).
public enum BrainCommandKind: String, Sendable, CaseIterable {
    case signIn, join, leave, accept, snooze, rejoin, still, done, autoOn, autoOff, watchOnlyOn, watchOnlyOff
    /// Reads the saved site's plug counts once (a read, never an action: watch-only allows it).
    case checkPlugs
    /// Stops the charging session (the iPhone's and Android's widget Stop).
    case stop
    /// Join + Auto as one command (0.3.11): the join, then, only once it finished, Auto on for the
    /// run it started, under one request row (`AccountRuntime.joinThenAuto`). A phone's
    /// Join + Auto can so never end joined without Auto because its own second send never came.
    case joinAuto

    /// The ChargePoint action this command makes; nil for commands that act on the brain only.
    public var action: CpOwnedAction? {
        switch self {
        case .join, .joinAuto: .join
        case .leave: .leave
        case .accept: .accept
        case .snooze: .snooze
        case .rejoin: .unsnooze
        case .still: .still
        case .done: .done
        case .stop: .stop
        case .signIn, .autoOn, .autoOff, .watchOnlyOn, .watchOnlyOff, .checkPlugs: nil
        }
    }

    /// The commands that act on ChargePoint (every one is refused while watch-only is on).
    public static let acting: [BrainCommandKind] = allCases.filter { $0.action != nil }

    /// The commands that answer what the owner was shown, so they must name it (`CommandTarget`); `leave`
    /// may (QA-183: an older app's names nothing, and is not checked).
    public static let targeted: Set<BrainCommandKind> = [.accept, .snooze, .rejoin, .still, .done]

    /// Auto's commands: they arm or disarm the run, and call no ChargePoint endpoint.
    public static let auto: Set<BrainCommandKind> = [.autoOn, .autoOff]

    /// The owner's watch-only switch.
    public static let watchOnly: Set<BrainCommandKind> = [.watchOnlyOn, .watchOnlyOff]
}

/// One part of a `CommandTarget`: left out (not checked: a client that does not name it, or too
/// many station ids to name), `null` (ChargePoint named none, and must still name none), or a value (and
/// ChargePoint must still name exactly it).
public enum TargetPart<Value: Sendable & Equatable>: Sendable, Equatable {
    case unchecked
    case absent
    case value(Value)

    init(_ value: Value?) { self = value.map(TargetPart.value) ?? .absent }

    func accepts(_ actual: Value?) -> Bool {
        switch self {
        case .unchecked: true
        case .absent: actual == nil
        case .value(let expected): actual == expected
        }
    }

    /// The value, nil when absent or unchecked.
    var given: Value? {
        if case .value(let value) = self { return value }
        return nil
    }
}

/// What the dashboard or the iPhone showed when the owner pressed accept, snooze, rejoin, still
/// or done: the waitlist phase, its chargers and the offer (the iPhone's `sameTargetKey`, without
/// the parts a client is not shown: the deadline and the session). An action is sent only while
/// ChargePoint still shows it.
public struct CommandTarget: Sendable, Equatable {
    /// At most this many station ids are accepted.
    public static let maxStations = 50

    public let phase: String
    /// Sorted and unique; nil when not given (not checked).
    public let stationIds: [Int64]?
    /// The offered charger.
    public let deviceId: TargetPart<Int64>
    /// The offered port.
    public let port: TargetPart<Int>
    /// When the offer's window began (ms), which tells one offer of a charger from the next.
    public let startMs: TargetPart<Int64>

    public init(phase: String, stationIds: [Int64]? = nil, deviceId: TargetPart<Int64> = .unchecked,
                port: TargetPart<Int> = .unchecked, startMs: TargetPart<Int64> = .unchecked) {
        self.phase = phase
        self.stationIds = stationIds.map { Array(Set($0)).sorted() }
        self.deviceId = deviceId
        self.port = port
        self.startMs = startMs
    }

    /// Whether `identity` (the preflight read) is still what the owner was shown: the same phase,
    /// and the same value (or the same absence) for each part the target names, as the iPhone's
    /// `sameTargetKey` compares them.
    public func matches(_ identity: CpObservedIdentity) -> Bool {
        guard phase == identity.phase else { return false }
        if let stationIds, stationIds != Array(Set(identity.stationIDs)).sorted() { return false }
        // The session is not part of an offer's target: `stop` names it in its own (`StopTarget`).
        return deviceId.accepts(identity.deviceID) && port.accepts(identity.port) && startMs.accepts(identity.startMs)
    }

    /// Whether a Leave from a card that showed this may leave what ChargePoint shows now (QA-183): never
    /// an offer or a held charger the owner had not seen. Looser than `matches`: a changed place, waiting
    /// state or snooze time is no other entry, nor is an offer accepted since, or one waiting again on
    /// the same stations. Any other state is left to Leave's own rules.
    func allowsLeave(of identity: CpObservedIdentity) -> Bool {
        let now = EntryStage(identity.phase)
        switch (EntryStage(phase), now) {
        case (_, .other), (.other, .waiting): return true
        case (_, .waiting): return sameStations(identity)
        case (.offered, .offered), (.held, .held), (.offered, .held):
            guard deviceId.accepts(identity.deviceID), port.accepts(identity.port) else { return false }
            // With no charger named on either side only the stations tell two of them apart (QA-212).
            if deviceId.given == nil, identity.deviceID == nil, !sameStations(identity) { return false }
            return phase != identity.phase || startMs.accepts(identity.startMs)
        case (.waiting, _), (.other, _), (.held, .offered): return false
        }
    }

    /// The same stations in any order; none named on either side says nothing.
    private func sameStations(_ identity: CpObservedIdentity) -> Bool {
        guard let stationIds, !stationIds.isEmpty, !identity.stationIDs.isEmpty else { return true }
        return Set(stationIds) == Set(identity.stationIDs)
    }

    /// What an entry in line gives its owner, from ChargePoint's waitlist state.
    private enum EntryStage {
        case waiting, offered, held, other

        init(_ phase: String) {
            switch phase {
            case "WAITING", "PENDING", "PASS": self = .waiting
            case "ACCEPT_PENDING": self = .offered
            case "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN": self = .held
            default: self = .other
            }
        }
    }
}

/// What `stop` names: the charging session the owner was shown (`stopTarget` in the snapshot).
public struct StopTarget: Sendable, Equatable {
    public let sessionId: Int64
    public init(sessionId: Int64) { self.sessionId = sessionId }

    /// Whether the preflight read still shows that session.
    public func matches(_ identity: CpObservedIdentity) -> Bool { identity.sessionID == sessionId }
}

/// One accepted owner command.
public struct BrainCommand: Sendable, Equatable {
    /// The snooze lengths the owner can pick: the phones' 10, 30 and 60, and 15 for older
    /// dashboards (Global Constraints).
    public static let snoozeMinutes: Set<Int> = [10, 15, 30, 60]

    public let requestId: UUID
    public let source: BrainRequestSource
    public let kind: BrainCommandKind
    /// `snooze` only: one of `snoozeMinutes`.
    public let minutes: Int?
    /// What the owner was shown (`BrainCommandKind.targeted`, and a `leave` that names it). Required for
    /// the first on the wire since 0.2.6 (`APIInput.targetRequired`).
    public let target: CommandTarget?
    /// `stop` only: the session it stops (required).
    public let stopTarget: StopTarget?
    /// Auto's own steps only (never from the wire): the offer decided on. The preflight must show
    /// the very same offer (`sameTargetKey`, as the iPhone's `validatePreflight`), else nothing is
    /// sent.
    let offer: CpObservedIdentity?
    /// The phone that sent it (its install id, lowercase), `iphone` source only: a run it starts
    /// is tied to that phone, and only that phone is pushed to (spec §5.3, §5.4).
    public let deviceId: String?
    /// Where on the phone it was sent from (`iphone` source only), for its request row.
    public let via: BrainCommandVia?

    public init(requestId: UUID, source: BrainRequestSource, kind: BrainCommandKind, minutes: Int? = nil,
                target: CommandTarget? = nil, stopTarget: StopTarget? = nil, deviceId: String? = nil,
                via: BrainCommandVia? = nil) {
        self.init(requestId: requestId, source: source, kind: kind, minutes: minutes, target: target, offer: nil,
                  stopTarget: stopTarget, deviceId: deviceId, via: via)
    }

    init(requestId: UUID, source: BrainRequestSource, kind: BrainCommandKind, minutes: Int?,
         target: CommandTarget?, offer: CpObservedIdentity?, stopTarget: StopTarget? = nil, deviceId: String? = nil,
         via: BrainCommandVia? = nil) {
        self.requestId = requestId
        self.source = source
        self.kind = kind
        self.minutes = minutes
        self.target = target
        self.offer = offer
        self.stopTarget = stopTarget
        self.deviceId = deviceId
        self.via = source == .iphone ? via : nil
    }

    /// The request row's first step: "Received from iPhone (Widget)", or "Received from Dashboard".
    var receivedLabel: String {
        "Received from \(source.title)" + (via.map { " (\($0.title))" } ?? "")
    }
}

/// Hands commands the API accepted (202) to the runtime, one at a time, in order. One per
/// account (`AccountHost`): no command ever waits behind another account's.
///
/// Every command is already recorded in the event store (`AccountRuntime.acceptCommand`) before it
/// is queued, so a queued command shows as running, survives as `dropped` across a restart, and
/// a replayed id is refused by the store, not by this queue's memory.
///
/// Bounded: the API reserves a slot before it records the command (`reserve`), so when
/// `capacity` commands are waiting a new one is refused (429) with nothing recorded. A reserved
/// slot is either filled (`enqueue`) or given back (`release`).
/// Exactly one consumer, `run(on:)`, which the host runs as a service and cancels at shutdown.
/// `close(dropping:)` ends it for good (the account is being removed).
public actor CommandQueue {
    private let stream: AsyncStream<BrainCommand>
    private let continuation: AsyncStream<BrainCommand>.Continuation
    private let capacity: Int
    /// Reserved or queued, not yet taken by the consumer.
    private var held = 0
    /// `close` ran: nothing more is taken, and what still waits is dropped.
    private var closed = false
    private var consuming = false
    private var consumerEnded: [CheckedContinuation<Void, Never>] = []

    /// The note on a command dropped because its account was removed.
    public static let removedNote = "Account removed"

    public init(capacity: Int = 8) {
        (stream, continuation) = AsyncStream.makeStream(of: BrainCommand.self, bufferingPolicy: .unbounded)
        self.capacity = max(1, capacity)
    }

    /// Claims a slot; false when the queue is full or closed.
    public func reserve() -> Bool {
        guard !closed, held < capacity else { return false }
        held += 1
        return true
    }

    /// Gives back a reserved slot (the command was a duplicate, or could not be recorded).
    public func release() {
        held = max(0, held - 1)
    }

    /// Queues a recorded command into the slot reserved for it.
    public func enqueue(_ command: BrainCommand) {
        continuation.yield(command)
    }

    /// Runs each command on `runtime` until the task is cancelled or the queue is closed. A
    /// command in flight at cancellation is cancelled with it (its ChargePoint call ends as a
    /// transport error); ones still waiting stay `received` in the store and become `dropped`
    /// ("Brain restarted") at the next boot. After `close`, the one in flight finishes and the
    /// ones still waiting are dropped ("Account removed").
    public func run(on runtime: AccountRuntime) async {
        consuming = true
        defer { consumerDone() }
        for await command in stream {
            release()
            if closed {
                await runtime.dropCommand(command, note: Self.removedNote)
                continue
            }
            guard !Task.isCancelled else { break }
            switch command.kind {
            case .signIn: await runtime.runSignIn(requestId: command.requestId)
            case .watchOnlyOn, .watchOnlyOff: await runtime.runWatchOnly(command)
            case .checkPlugs: await runtime.runPlugCheck(command)
            default: await runtime.runCommand(command)
            }
        }
    }

    /// Takes no more commands: the one running finishes, every one still waiting is dropped on
    /// `runtime`. Returns once none is left (with no consumer running, it drops them itself).
    public func close(dropping runtime: AccountRuntime) async {
        guard !closed else { return }
        closed = true
        continuation.finish()
        if consuming {
            await withCheckedContinuation { consumerEnded.append($0) }
            return
        }
        for await command in stream {
            release()
            await runtime.dropCommand(command, note: Self.removedNote)
        }
    }

    private func consumerDone() {
        consuming = false
        let waiting = consumerEnded
        consumerEnded = []
        waiting.forEach { $0.resume() }
    }
}
