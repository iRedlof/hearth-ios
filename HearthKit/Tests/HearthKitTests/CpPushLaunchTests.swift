import Foundation
import Testing
@testable import HearthKit

/// QA-53 (DTS, developer.apple.com/forums/thread/835188): at every launch the app asks iOS for its
/// push registration and subscribes to the push-to-start token at once, before brain mode is
/// known; what is done with the tokens (registering them with Hearth Brain) still waits for brain
/// mode. The launch also records how long the push-to-start token took to come, never the token.
@Suite struct CpPushLaunchTests {
    private static let start = String(repeating: "cd", count: 40)
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func context(brainMode: Bool) -> CpPushContext {
        CpPushContext(brainMode: brainMode, deviceId: "5f0c3d1e-8a2b-4c6d-9e7f-102938475600", environment: .sandbox,
                      scope: "scope-home", awaitsPushToStart: false)
    }

    @Test func launchRegistersAndSubscribesBeforeBrainModeIsKnown() async {
        let rig = Rig(context: nil)          // brain mode not known yet: no context at all
        let task = rig.launch.start()
        await rig.subscribed.wait()
        await waitUntil { rig.registerCalls.value == 1 }
        #expect(rig.registerCalls.value == 1, "asked iOS for the push registration")
        #expect(rig.readNow.value == 1, "read ActivityKit's current push-to-start token at once")
        rig.finish()
        await task.value
        #expect(await rig.sent.value.isEmpty, "nothing goes to the brain before brain mode")
    }

    @Test func uploadingStillWaitsForBrainMode() async {
        let rig = Rig(context: nil)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        rig.yield(Self.start)
        await rig.arrived.wait()
        await rig.registrar.idle()
        #expect(await rig.sent.value.isEmpty, "a token that came early is held, not sent")
        // Brain mode becomes known: the next nudge sends the held token.
        rig.contextBox.set(Self.context(brainMode: true))
        await rig.registrar.nudge()
        await rig.registrar.idle()
        let sent = await rig.sent.value
        #expect(sent.count == 1)
        #expect(sent.first?.pushToStartToken == Self.start)
        rig.finish()
        await task.value
    }

    /// Review item 1: the stream is subscribed first, never behind the registration's main-actor
    /// hop (a background launch can be suspended in between).
    @Test func theSubscriptionComesBeforeTheRegistrationCompletes() async {
        let rig = Rig(context: nil, registrationHeld: true)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        #expect(!rig.registered.isRaised, "subscribed while the registration is still running")
        rig.releaseRegistration()
        await rig.registered.wait()
        rig.finish()
        await task.value
    }

    /// Review item 1: the token ActivityKit holds at launch goes straight to the registrar: no wake
    /// (and its brain read) on every launch while a card shows.
    @Test func theAtLaunchTokenMakesNoWake() async {
        let rig = Rig(context: nil, tokenNow: Self.start)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        await waitUntil { rig.atLaunch.value == 1 }
        rig.finish()
        await task.value
        #expect(rig.atLaunch.value == 1)
        #expect(rig.wakes.value == 0)
    }

    /// Review item 2: the stream's first yield is the token ActivityKit already held: not a change,
    /// no "tokenChanged", no wake. A new one is.
    @Test func aTokenEqualToTheLastSeenIsSkipped() async {
        let rig = Rig(context: nil, tokenNow: Self.start)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        rig.yield(Self.start)
        rig.yield(Self.start)
        rig.yield(Self.start + "00")
        rig.yield(Self.start + "00")
        rig.finish()
        await task.value
        #expect(rig.wakes.value == 1, "one real change")
        #expect(rig.notes.value == [.atLaunch])
    }

    @Test func aTokenHeldAtLaunchIsSaidToBeThereAtLaunch() async {
        let rig = Rig(context: nil, tokenNow: Self.start)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        rig.finish()
        await task.value
        #expect(rig.notes.value == [.atLaunch])
    }

    @Test(arguments: [(3.0, CpPushToStartArrival.under5s), (14.0, .under15s), (59.0, .under60s)])
    func theFirstTokenIsTimedFromLaunch(_ after: TimeInterval, _ bucket: CpPushToStartArrival) async {
        let rig = Rig(context: nil)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        rig.clock.set(Self.t0.addingTimeInterval(after))
        rig.yield(Self.start)
        await rig.arrived.wait()
        rig.yield(Self.start + "00")      // a rotation later is not a first arrival
        rig.finish()
        await task.value
        #expect(rig.notes.value == [bucket])
    }

    @Test func noTokenIn60SecondsIsSaidOnceAndALateOneToo() async {
        let rig = Rig(context: nil)
        let task = rig.launch.start()
        await rig.subscribed.wait()
        await rig.releaseTimeout()
        #expect(rig.notes.value == [.noneIn60s])
        rig.clock.set(Self.t0.addingTimeInterval(90))
        rig.yield(Self.start)
        await rig.arrived.wait()
        rig.finish()
        await task.value
        #expect(rig.notes.value == [.noneIn60s, .late])
        #expect(rig.timeouts.value == [CpPushLaunch.noTokenAfter])
    }

    @Test func theNoteWordsFitTheDiagnostics() {
        for arrival in CpPushToStartArrival.allCases {
            #expect(arrival.rawValue.count <= CpPhoneDiagnosticPolicy.maxWordLength)
        }
    }
}

/// Waits for `condition`, at most 5 s; a test fails rather than hangs (review item 6).
private func waitUntil(_ condition: @Sendable () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting", sourceLocation: sourceLocation)
            return
        }
        await Task.yield()
    }
}

/// A launch over a registrar, with ActivityKit and UIKit stood in for.
private final class Rig: Sendable {
    let contextBox: Box<CpPushContext?>
    let sent = SentBox()
    let registrar: CpPushRegistrar
    let registerCalls = Box(0)
    let readNow = Box(0)
    let notes = Box<[CpPushToStartArrival]>([])
    let timeouts = Box<[TimeInterval]>([])
    let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))
    let subscribed = Flag()
    let arrived = Flag()
    let registered = Flag()
    let atLaunch = Box(0)
    let wakes = Box(0)
    private let timeout = Flag()
    private let registration = Flag()
    private let stream: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    let launch: CpPushLaunch

    init(context: CpPushContext?, tokenNow: String? = nil, registrationHeld: Bool = false) {
        let contextBox = Box<CpPushContext?>(context), sent = self.sent
        self.contextBox = contextBox
        registrar = CpPushRegistrar(context: { contextBox.value }, send: { await sent.append($0); return .registered },
                                    sent: nil, rememberSent: { _ in }, sleep: { _ in })
        (stream, continuation) = AsyncStream<String>.makeStream()
        let registerCalls = registerCalls, readNow = readNow, notes = notes, timeouts = timeouts, clock = clock
        let subscribed = subscribed, arrived = arrived, timeout = timeout, stream = stream, registrar = registrar
        let registered = registered, registration = registration, atLaunch = atLaunch, wakes = wakes
        if !registrationHeld { registration.raise() }
        launch = CpPushLaunch(
            registerForRemoteNotifications: {
                registerCalls.set(registerCalls.value + 1)
                await registration.hold()
                registered.raise()
            },
            pushToStartTokenNow: { readNow.set(readNow.value + 1); return tokenNow },
            pushToStartTokens: { subscribed.raise(); return stream },
            atLaunchToken: { token in
                await registrar.setPushToStartToken(token)
                atLaunch.set(atLaunch.value + 1)
            },
            tokenArrived: { token in
                await registrar.setPushToStartToken(token)
                wakes.set(wakes.value + 1)
                arrived.raise()
            },
            now: { clock.value },
            sleep: { seconds in
                timeouts.set(timeouts.value + [seconds])
                await timeout.hold()
            },
            note: { notes.set(notes.value + [$0]) })
    }

    func yield(_ token: String) { continuation.yield(token) }
    func finish() { continuation.finish() }
    func releaseRegistration() { registration.raise() }
    func releaseTimeout() async {
        timeout.raise()
        let notes = notes
        await waitUntil { !notes.value.isEmpty }
    }
}

private actor SentBox {
    private(set) var value: [CpPushRegistration] = []
    func append(_ registration: CpPushRegistration) { value.append(registration) }
}

private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { lock.withLock { stored = value } }
}

/// Raised once; `wait` returns once it is, or when cancelled. A test's own wait is bounded
/// (`waitUntil`): it fails rather than hangs.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    func raise() { lock.withLock { raised = true } }
    /// Stood-in iOS waits (the registration, the 60 s timer): until raised or cancelled.
    func hold() async { while !isRaised, !Task.isCancelled { await Task.yield() } }
    /// A test's wait: at most 5 s.
    func wait(sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil({ self.isRaised }, sourceLocation: sourceLocation)
    }
}
