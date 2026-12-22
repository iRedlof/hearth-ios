import Foundation

/// Plug counts while Hearth Brain runs ChargePoint. The brain reads the public plug counts only
/// when asked (`checkPlugs`, read-only, taken while watch-only is on, no target), so a refresh the
/// owner asks for — Check now, opening the app, pulling to refresh — asks for them when they are
/// missing or older than 2 minutes. The widget's own timeline never asks, and nothing polls.
public enum CpBrainPlugCheck {
    public enum Trigger: Sendable, Equatable {
        /// "Check ChargePoint now" (the widget's refresh key, Shortcuts).
        case checkNow
        /// The app coming to the foreground.
        case foreground
        /// Pull to refresh on Home.
        case pullToRefresh
        /// The widget's own timeline refresh: never asks.
        case timeline
    }

    /// Counts younger than this are not asked for again, nor is a second ask sent within it (the
    /// brain's own cooldown).
    public static let freshFor: TimeInterval = 120
    /// The longest the ask waits for its outcome before the snapshot is read again.
    public static let ackWindow: TimeInterval = 5
    public static let request = CpBrainCommandRequest(word: "checkPlugs", minutes: nil, feedbackName: "checkPlugs")

    public static func due(trigger: Trigger, brainMode: Bool, plugsCheckedAt: Date?, lastAsked: Date?,
                           now: Date) -> Bool {
        guard brainMode, trigger != .timeline else { return false }
        if let plugsCheckedAt, isRecent(plugsCheckedAt, now: now) { return false }
        if let lastAsked, isRecent(lastAsked, now: now) { return false }
        return true
    }

    /// Asks the brain and waits at most `window` for the outcome (`CpBrainCommandRun`).
    public static func send(calls: CpBrainCommandCalls, window: TimeInterval = ackWindow) async -> CpBrainCommandResult {
        await CpBrainCommandRun.run(request, target: nil, calls: calls, window: window)
    }

    /// When due: stamps the ask, sends it, then reads the snapshot again and reloads the widget,
    /// whatever the outcome (the brain's note says why it read nothing). True when it asked.
    @discardableResult
    public static func run(trigger: Trigger, brainMode: Bool, plugsCheckedAt: Date?, lastAsked: Date?, now: Date,
                           recordAsked: (Date) -> Void, send: () async -> CpBrainCommandResult,
                           reread: () async -> Void, reload: () -> Void) async -> Bool {
        guard due(trigger: trigger, brainMode: brainMode, plugsCheckedAt: plugsCheckedAt, lastAsked: lastAsked,
                  now: now) else { return false }
        recordAsked(now)
        _ = await send()
        await reread()
        reload()
        return true
    }

    /// Within `freshFor` before `now`; a time far in the future (a clock set back) is not recent.
    private static func isRecent(_ date: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age < freshFor && age > -freshFor
    }
}

/// One plug ask at a time in a process (Simulator QA M2). A cold launch asked twice at once (the
/// app appearing and the scene turning active): both read the last-asked stamp before either wrote
/// it, so two `checkPlugs` went out. An ask that arrives while one runs waits for it and shares its
/// answer; the next ask after it sees its stamp (`CpBrainPlugCheck.due`).
public actor CpBrainPlugAskGate {
    public static let shared = CpBrainPlugAskGate()
    private var inFlight: Task<Bool, Never>?
    private let now: @Sendable () -> Date
    /// When the ask that is running began; nil when none is.
    public private(set) var began: Date?

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// True when `ask` (or the ask it joined) asked the brain.
    public func run(_ ask: @escaping @Sendable () async -> Bool) async -> Bool {
        if let inFlight { return await end(inFlight) }
        let task = Task { await ask() }
        inFlight = task
        began = now()
        return await end(task)
    }

    /// The ask's answer. Whoever sees it end first clears it, so a caller that asks again right after
    /// never joins the finished one.
    private func end(_ task: Task<Bool, Never>) async -> Bool {
        let asked = await task.value
        if inFlight == task { inFlight = nil; began = nil }
        return asked
    }
}
