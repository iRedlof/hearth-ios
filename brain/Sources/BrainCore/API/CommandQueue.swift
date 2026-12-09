import Foundation
import HearthCore

/// The owner commands, by their wire names (`StoreVocabulary.postable`, ha-dashboard's
/// `CommandKind`).
public enum BrainCommandKind: String, Sendable, CaseIterable {
    case signIn, join, leave, accept, snooze, rejoin, still, done, autoOn, autoOff, watchOnlyOn, watchOnlyOff

    /// The ChargePoint action this command makes; nil for commands that act on the brain only.
    public var action: CpOwnedAction? {
        switch self {
        case .join: .join
        case .leave: .leave
        case .accept: .accept
        case .snooze: .snooze
        case .rejoin: .unsnooze
        case .still: .still
        case .done: .done
        case .signIn, .autoOn, .autoOff, .watchOnlyOn, .watchOnlyOff: nil
        }
    }

    /// The commands that act on ChargePoint (every one is refused while watch-only is on).
    public static let acting: [BrainCommandKind] = allCases.filter { $0.action != nil }

    /// The commands that answer what the owner was shown, so they may name it (`CommandTarget`).
    public static let targeted: Set<BrainCommandKind> = [.accept, .snooze, .rejoin, .still, .done]

    /// Auto's commands: they arm or disarm the run, and call no ChargePoint endpoint.
    public static let auto: Set<BrainCommandKind> = [.autoOn, .autoOff]

    /// The owner's watch-only switch.
    public static let watchOnly: Set<BrainCommandKind> = [.watchOnlyOn, .watchOnlyOff]
}

/// What the dashboard or the iPhone showed when the owner pressed accept, snooze, rejoin, still
/// or done: the waitlist phase and its chargers (the iPhone's `sameTargetKey`, without the parts
/// a client is not shown). An action is sent only while ChargePoint still shows it.
public struct CommandTarget: Sendable, Equatable {
    /// At most this many station ids are accepted.
    public static let maxStations = 50

    public let phase: String
    /// Sorted and unique; nil when not given.
    public let stationIds: [Int64]?
    public let deviceId: Int64?

    public init(phase: String, stationIds: [Int64]? = nil, deviceId: Int64? = nil) {
        self.phase = phase
        self.stationIds = stationIds.map { Array(Set($0)).sorted() }
        self.deviceId = deviceId
    }

    /// Whether `identity` (the preflight read) is still what the owner was shown: the same phase,
    /// and the same chargers for each part the target names.
    public func matches(_ identity: CpObservedIdentity) -> Bool {
        guard phase == identity.phase else { return false }
        if let stationIds, stationIds != Array(Set(identity.stationIDs)).sorted() { return false }
        if let deviceId, deviceId != identity.deviceID { return false }
        return true
    }
}

/// One accepted owner command.
public struct BrainCommand: Sendable, Equatable {
    /// The snooze lengths the owner can pick (Global Constraints).
    public static let snoozeMinutes: Set<Int> = [15, 30, 60]

    public let requestId: UUID
    public let source: BrainRequestSource
    public let kind: BrainCommandKind
    /// `snooze` only: 15, 30 or 60.
    public let minutes: Int?
    /// What the owner was shown (`BrainCommandKind.targeted` only); nil from an older client.
    public let target: CommandTarget?
    /// Auto's own steps only (never from the wire): the offer decided on. The preflight must show
    /// the very same offer (`sameTargetKey`, as the iPhone's `validatePreflight`), else nothing is
    /// sent.
    let offer: CpObservedIdentity?

    public init(requestId: UUID, source: BrainRequestSource, kind: BrainCommandKind, minutes: Int? = nil,
                target: CommandTarget? = nil) {
        self.init(requestId: requestId, source: source, kind: kind, minutes: minutes, target: target, offer: nil)
    }

    init(requestId: UUID, source: BrainRequestSource, kind: BrainCommandKind, minutes: Int?,
         target: CommandTarget?, offer: CpObservedIdentity?) {
        self.requestId = requestId
        self.source = source
        self.kind = kind
        self.minutes = minutes
        self.target = target
        self.offer = offer
    }
}

/// Hands commands the API accepted (202) to the runtime, one at a time, in order.
///
/// Every command is already recorded in the event store (`BrainRuntime.acceptCommand`) before it
/// is queued, so a queued command shows as running, survives as `dropped` across a restart, and
/// a replayed id is refused by the store, not by this queue's memory.
///
/// Bounded: the API reserves a slot before it records the command (`reserve`), so when
/// `capacity` commands are waiting a new one is refused (429) with nothing recorded. A reserved
/// slot is either filled (`enqueue`) or given back (`release`).
/// Exactly one consumer, `run(on:)`, which the server runs as a service and cancels at shutdown.
public actor CommandQueue {
    private let stream: AsyncStream<BrainCommand>
    private let continuation: AsyncStream<BrainCommand>.Continuation
    private let capacity: Int
    /// Reserved or queued, not yet taken by the consumer.
    private var held = 0

    public init(capacity: Int = 8) {
        (stream, continuation) = AsyncStream.makeStream(of: BrainCommand.self, bufferingPolicy: .unbounded)
        self.capacity = max(1, capacity)
    }

    /// Claims a slot; false when the queue is full.
    public func reserve() -> Bool {
        guard held < capacity else { return false }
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

    /// Runs each command on `runtime` until the task is cancelled. A command in flight at
    /// cancellation is cancelled with it (its ChargePoint call ends as a transport error); ones
    /// still waiting stay `received` in the store and become `dropped` ("Brain restarted") at
    /// the next boot.
    public func run(on runtime: BrainRuntime) async {
        for await command in stream {
            guard !Task.isCancelled else { break }
            release()
            switch command.kind {
            case .signIn: await runtime.runSignIn(requestId: command.requestId)
            case .watchOnlyOn, .watchOnlyOff: await runtime.runWatchOnly(command)
            default: await runtime.runCommand(command)
            }
        }
    }
}
