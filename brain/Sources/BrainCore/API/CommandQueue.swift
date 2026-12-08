import Foundation

/// One accepted owner command. Phase 1 accepts only "Sign in now".
public struct BrainCommand: Sendable, Equatable {
    public let requestId: UUID
    public let source: BrainRequestSource

    public init(requestId: UUID, source: BrainRequestSource) {
        self.requestId = requestId
        self.source = source
    }
}

/// Hands commands the API accepted (202) to the runtime, one at a time, in order.
///
/// Every command is already recorded in the event store (`BrainRuntime.acceptSignIn`) before it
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
            await runtime.runSignIn(requestId: command.requestId)
        }
    }
}
