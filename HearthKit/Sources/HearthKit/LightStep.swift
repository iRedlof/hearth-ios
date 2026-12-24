import Foundation

/// A light's command and the wait for its result, after its tap has ended (QA-390). iOS draws nothing while an intent runs, so the
/// tap is recorded and handed off (`widgetStepPerform`), and the redraw after it says "Turning off…" at once.
///
/// The wait was put into the intent for a Home Assistant that answers a light's call before the light has changed (Hue,
/// Zigbee2MQTT): the one redraw after the tap then still showed the old state, and the timed one after it is not guaranteed. The
/// step keeps that promise: it reads the light until the change shows, and asks for one redraw at its end.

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
    /// Not by the end of the tile's own wait: the redraw shows what Home Assistant says then.
    case noAnswer
    case unavailable
    /// The light couldn't be read, or the command failed or came too late to be sent.
    case failed
    case replaced
    /// iOS took the time back: the widget's next timed read shows the result (`lightsNextReload`).
    case stopped

    /// Whether the widget is redrawn. A newer tap's step does it for a replaced one.
    public var redraws: Bool { self != .replaced && self != .stopped }
    /// Whether the tile stops waiting now. Without an answer its own time has run out by itself.
    public var clearsMark: Bool { redraws && self != .noAnswer }
}

/// Reads the light, sends its one command, then reads it every `lightTogglePollInterval` until it shows `turnOn` or the tile's
/// wait, counted from the tap, is over. Never sends twice. A failed or stale reading after the command is no answer yet.
public func runLightStep(turnOn: Bool, tappedAt: Date,
                         isReplaced: @Sendable () -> Bool,
                         read: @escaping @Sendable () async throws -> LightReading,
                         send: @Sendable () async throws -> Void,
                         now: @Sendable () -> Date = { .now },
                         sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async -> LightStepEnding {
    do {
        guard try await read().available else { return .unavailable }
        if isReplaced() { return .replaced }
        try await send()
    } catch { return Task.isCancelled ? .stopped : .failed }
    while true {
        do { try await sleep(lightTogglePollInterval) } catch { return .stopped }
        if isReplaced() { return .replaced }
        let left = lightTogglePollTimeLeft(elapsed: now().timeIntervalSince(tappedAt))
        let reading = await withinTimeLimit(left) { try? await read() }
        if Task.isCancelled { return .stopped }
        switch lightTogglePollStep(on: reading?.on, available: reading?.available ?? false, turnOn: turnOn,
                                   elapsed: now().timeIntervalSince(tappedAt)) {
        case .reached: return .shown
        case .giveUp: return .noAnswer
        case .wait: continue
        }
    }
}
