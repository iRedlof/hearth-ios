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
/// - Bounded: when `capacity` commands are already waiting, a new one is refused (`full`), so
///   the caller answers 429 instead of dropping it silently.
/// - Idempotent: a request id accepted before (a client's retry) is accepted again without
///   running twice.
/// - Exactly one consumer, `run(on:)`, which the server runs as a service and cancels at shutdown.
public actor CommandQueue {
    public enum Submission: Sendable, Equatable {
        case accepted, duplicate, full
    }

    /// How many request ids are remembered for the duplicate check.
    static let rememberedIds = 256

    private let stream: AsyncStream<BrainCommand>
    private let continuation: AsyncStream<BrainCommand>.Continuation
    private let capacity: Int
    private var waiting = 0
    private var seen: [UUID] = []

    public init(capacity: Int = 8) {
        let capacity = max(1, capacity)
        (stream, continuation) = AsyncStream.makeStream(of: BrainCommand.self, bufferingPolicy: .unbounded)
        self.capacity = capacity
    }

    public func submit(_ command: BrainCommand) -> Submission {
        if seen.contains(command.requestId) { return .duplicate }
        guard waiting < capacity else { return .full }
        waiting += 1
        seen = Array((seen + [command.requestId]).suffix(Self.rememberedIds))
        continuation.yield(command)
        return .accepted
    }

    /// Runs each command on `runtime` until the task is cancelled. A command in flight at
    /// cancellation is cancelled with it (its ChargePoint call ends as a transport error); ones
    /// still waiting are never started, so they never reach the store (the client's 15 s
    /// acknowledgement timeout covers them).
    public func run(on runtime: BrainRuntime) async {
        for await command in stream {
            guard !Task.isCancelled else { break }
            taken()
            await runtime.signInNow(requestId: command.requestId, source: command.source)
        }
    }

    private func taken() {
        waiting = max(0, waiting - 1)
    }
}
