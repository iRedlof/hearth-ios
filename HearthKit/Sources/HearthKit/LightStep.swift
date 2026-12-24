import Foundation

/// A light's command and the wait for its result (QA-390). iOS draws nothing while an intent runs, but the redraw after it always
/// comes, while one asked for later may be refused. So the tap is recorded and handed off (`widgetStepPerform`), and the intent
/// waits a short time for the step (`LightTapWait`): a light that has changed by then is shown by the tap's own redraw. If not, that
/// redraw says "Turning off…", and the step reads on until the change shows and asks for one more at its end. Should iOS refuse it,
/// the timeline's own entry for the end of the wait says "No answer" (`lightsPagedPanel`), never the old state.

/// How long a tap waits for its result, in seconds from the tap, its reads and command included.
public let lightTapWaitLimit: TimeInterval = 0.8

/// The pauses before the first reads after the command, in seconds: early, so that a light that changes as it answers is seen while
/// its tap still waits. Then every `lightTogglePollInterval`.
let lightStepFirstReads: [TimeInterval] = [0.1, 0.2, 0.2]

/// Which side draws a light's result: the tap while it still waits, else the step. Exactly one of them, however the two meet.
public final class LightTapWait: @unchecked Sendable {
    private let lock = NSLock()
    private var ended: LightStepEnding?
    private var tapLeft = false
    private let signal = AsyncStream<Void>.makeStream()

    public init() {}

    /// The step has ended. True: its tap no longer waits, so the redraw is the step's to ask for.
    public func end(_ ending: LightStepEnding) -> Bool {
        let left = lock.withLock { () -> Bool in
            if !tapLeft { ended = ending }
            return tapLeft
        }
        signal.continuation.finish()
        return left
    }

    /// How the step ended, if it does within `seconds`: the tap's to draw. nil: the step draws it.
    public func ending(within seconds: TimeInterval) async -> LightStepEnding? {
        let stream = signal.stream
        _ = await withinTimeLimit(seconds) { () -> Bool? in
            for await _ in stream {}
            return true
        }
        return lock.withLock {
            tapLeft = ended == nil
            return ended
        }
    }
}

/// One reading of a light.
public struct LightReading: Equatable, Sendable {
    public let on: Bool?
    public let available: Bool
    public init(on: Bool?, available: Bool) { self.on = on; self.available = available }
}

/// Whether a newer tap on the same light took over from `tap`. A mark that is gone is no newer tap: the redraw after the tap drops
/// it when it sees the change, but also when Home Assistant didn't answer that redraw, and then the command must still go.
public func lightTapIsReplaced(stored: LightPending?, tap: LightPending) -> Bool { stored != nil && stored != tap }

/// How a light's step ended.
public enum LightStepEnding: String, CaseIterable, Sendable {
    /// Home Assistant shows what was asked for.
    case shown
    /// Not by the end of the tile's own wait, whether Home Assistant had the command or not: the redraw shows what it says then.
    case noAnswer
    case unavailable
    /// Nothing was switched for sure: the light couldn't be read, the command came too late to be sent, or it was refused.
    case failed
    case replaced
    /// iOS took the time back before the result: the tile waits on, and the redraw reads.
    case stopped

    /// Whether the widget is redrawn. A newer tap's step does it for a replaced one.
    public var redraws: Bool { self != .replaced }
    /// Whether the tile stops waiting now. Without an answer its own time has run out by itself.
    public var clearsMark: Bool { self == .shown || self == .unavailable || self == .failed }
}

/// Reads the light, sends its one command, then reads it (`lightStepFirstReads`, then every `lightTogglePollInterval`) until it
/// shows `turnOn` or the tile's wait, counted from the tap, is over. Never sends twice. A failed or stale reading after the command is no answer yet, nor is a
/// command that may have arrived though its answer didn't (a timeout, a lost connection, a 5xx or 401): only one that never left, or
/// that Home Assistant refused, ends the wait. `mayLeave` is asked at the request itself.
public func runLightStep(turnOn: Bool, tappedAt: Date,
                         isReplaced: @Sendable () -> Bool,
                         read: @escaping @Sendable () async throws -> LightReading,
                         mayLeave: @escaping @Sendable () -> Bool,
                         send: @Sendable (_ mayLeave: @escaping @Sendable () -> Bool) async throws -> Void,
                         now: @Sendable () -> Date = { .now },
                         sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async -> LightStepEnding {
    let left = TileSendLeft()
    do {
        guard try await read().available else { return .unavailable }
        if isReplaced() { return .replaced }
        try await send {
            guard mayLeave() else { return false }
            left.set()
            return true
        }
    } catch {
        if Task.isCancelled { return left.value ? .stopped : .failed }
        guard left.value else { return .failed }
        if case .refused = widgetSendFailure(error), !haAnswered401(error) { return .failed }
    }
    var pauses = lightStepFirstReads[...]
    while true {
        let pause = min(pauses.popFirst() ?? lightTogglePollInterval,
                        lightTogglePollTimeLeft(elapsed: now().timeIntervalSince(tappedAt)))
        do { try await sleep(pause) } catch { return .stopped }
        if isReplaced() { return .replaced }
        let time = lightTogglePollTimeLeft(elapsed: now().timeIntervalSince(tappedAt))
        let reading = await withinTimeLimit(time) { try? await read() }
        if Task.isCancelled { return .stopped }
        switch lightTogglePollStep(on: reading?.on, available: reading?.available ?? false, turnOn: turnOn,
                                   elapsed: now().timeIntervalSince(tappedAt)) {
        case .reached: return .shown
        case .giveUp: return .noAnswer
        case .wait: continue
        }
    }
}
