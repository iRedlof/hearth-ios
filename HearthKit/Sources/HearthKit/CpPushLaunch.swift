import Foundation

/// How long after launch the push-to-start token first came (QA-53), for the phone's diagnostics.
/// Never the token. Per process (each launch starts again) and by the wall clock, so a launch
/// suspended in the background counts its suspension too: a `none60s` said late (after the app
/// was suspended past 60 s) is expected.
public enum CpPushToStartArrival: String, CaseIterable, Sendable {
    /// ActivityKit already held one at launch.
    case atLaunch
    case under5s = "s<5"
    case under15s = "s<15"
    case under60s = "s<60"
    /// None by `CpPushLaunch.noTokenAfter`.
    case noneIn60s = "none60s"
    /// The first came after that (said again, once, when it does).
    case late

    static func after(_ seconds: TimeInterval) -> CpPushToStartArrival {
        switch seconds {
        case ..<5: .under5s
        case ..<15: .under15s
        case ..<CpPushLaunch.noTokenAfter: .under60s
        default: .late
        }
    }
}

/// What the app asks of iOS at every launch, before brain mode is known (QA-53; Apple DTS,
/// developer.apple.com/forums/thread/835188), in this order: the push-to-start token stream,
/// subscribed first (a background launch can be suspended at any await), then, alongside and not
/// awaited, the remote-notification registration (no prompt: the notification permission stays
/// where it was), and ActivityKit's current token. The current token goes straight to the
/// registrar (`atLaunchToken`: no wake, so no brain read on every launch); each new one from the
/// stream to `tokenArrived`, never one equal to the last seen. The registrar sends to Hearth Brain
/// only in brain mode. It also says, once, how long the first token took, or that none came in
/// `noTokenAfter`.
public struct CpPushLaunch: Sendable {
    public static let noTokenAfter: TimeInterval = 60

    private let registerForRemoteNotifications: @Sendable () async -> Void
    private let pushToStartTokenNow: @Sendable () -> String?
    private let pushToStartTokens: @Sendable () -> AsyncStream<String>
    private let atLaunchToken: @Sendable (String) async -> Void
    private let tokenArrived: @Sendable (String) async -> Void
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let note: @Sendable (CpPushToStartArrival) -> Void

    public init(registerForRemoteNotifications: @escaping @Sendable () async -> Void,
                pushToStartTokenNow: @escaping @Sendable () -> String?,
                pushToStartTokens: @escaping @Sendable () -> AsyncStream<String>,
                atLaunchToken: @escaping @Sendable (String) async -> Void,
                tokenArrived: @escaping @Sendable (String) async -> Void,
                now: @escaping @Sendable () -> Date,
                sleep: @escaping @Sendable (TimeInterval) async -> Void,
                note: @escaping @Sendable (CpPushToStartArrival) -> Void) {
        self.registerForRemoteNotifications = registerForRemoteNotifications
        self.pushToStartTokenNow = pushToStartTokenNow; self.pushToStartTokens = pushToStartTokens
        self.atLaunchToken = atLaunchToken; self.tokenArrived = tokenArrived; self.now = now; self.sleep = sleep; self.note = note
    }

    /// Runs for the app's life: it ends only when the token stream does.
    @discardableResult
    public func start() -> Task<Void, Never> {
        let launch = self
        return Task { await launch.run() }
    }

    private func run() async {
        let launchedAt = now()
        // First: subscribed before anything else can await.
        let tokens = pushToStartTokens()
        let first = CpPushToStartFirst()
        let (register, sleep, note, now) = (registerForRemoteNotifications, self.sleep, self.note, self.now)
        await withTaskGroup(of: Void.self) { group in
            // Alongside, never awaited before the stream.
            group.addTask { await register() }
            if let token = pushToStartTokenNow(), first.arrive(token) {
                note(.atLaunch)
                await atLaunchToken(token)
            }
            if !first.hasArrived {
                group.addTask {
                    await sleep(Self.noTokenAfter)
                    // The stream ended first (the launch's life is over): nothing to say.
                    guard !Task.isCancelled, first.timeOut() else { return }
                    note(.noneIn60s)
                }
            }
            for await token in tokens {
                // The stream's first yield is the token held at launch: not a change.
                guard first.changes(to: token) else { continue }
                if let arrival = first.arrival(after: now().timeIntervalSince(launchedAt)) { note(arrival) }
                await tokenArrived(token)
            }
            group.cancelAll()
        }
    }
}

/// Whether the first token came (and the last one seen), and whether the 60 s note was said first.
private final class CpPushToStartFirst: @unchecked Sendable {
    private let lock = NSLock()
    private var arrived = false
    private var timedOut = false
    private var last: String?

    var hasArrived: Bool { lock.withLock { arrived } }

    /// The token held at launch: true when it is one (it is the last seen from now on).
    func arrive(_ token: String) -> Bool {
        lock.withLock {
            arrived = true
            last = token
            return true
        }
    }

    /// True for a token other than the last seen, which it then is.
    func changes(to token: String) -> Bool {
        lock.withLock {
            guard token != last else { return false }
            last = token
            return true
        }
    }

    /// True when the 60 s passed with no token (the note is said).
    func timeOut() -> Bool {
        lock.withLock {
            guard !arrived else { return false }
            timedOut = true
            return true
        }
    }

    /// The first token's arrival, nil for every later one.
    func arrival(after seconds: TimeInterval) -> CpPushToStartArrival? {
        lock.withLock {
            guard !arrived else { return nil }
            arrived = true
            return timedOut ? .late : .after(seconds)
        }
    }
}
