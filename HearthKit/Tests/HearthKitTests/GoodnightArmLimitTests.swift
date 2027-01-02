import Foundation
import Testing
@testable import HearthKit

/// Goodnight's Arm goes within 2 min of Goodnight's start, 15 s of its own step's start and 5 s of reading
/// the panel, or not at all.
@Suite("Goodnight never arms late")
struct GoodnightArmLimitTests {
    /// The wall clock, and one that can't be set and runs on while iOS has the app paused.
    private final class Clocks: @unchecked Sendable {
        private let lock = NSLock()
        private var wall = Date(timeIntervalSinceReferenceDate: 800_000_000)
        private var steady = ContinuousClock().now
        private var requests = 0
        var now: (Date, ContinuousClock.Instant) { lock.withLock { (wall, steady) } }
        func pass(wall seconds: Double, steady steadySeconds: Double) {
            lock.withLock { wall += seconds; steady = steady.advanced(by: .seconds(steadySeconds)) }
        }
        /// Counts a request, from 1.
        func request() -> Int { lock.withLock { requests += 1; return requests } }
    }

    private static let modes: [(GoodnightArmMode, String)] = [
        (.night, "alarm_control_panel/alarm_arm_night"), (.home, "alarm_control_panel/alarm_arm_home"),
    ]

    @Test("Held up before the Arm: one Arm up to 2 min after the start, none after",
          arguments: [(120.0, 120.0, true), (120.5, 120.5, false), (240, 240, false),
                      (0, 120.5, false), (120.5, 0, false), (-2, 0, false)])
    func heldUpBeforeTheArm(wall: Double, steady: Double, armed: Bool) async {
        for (mode, arm) in Self.modes {
            let clocks = Clocks(), house = GoodnightTestHouse()
            let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test",
                                  lockId: "lock.test_door", garageId: "")
            let result = await GoodnightRuntime.run(
                config: GoodnightConfig(enabled: true, armMode: mode), haConfig: config, now: clocks.now.0,
                injectedFetchState: { _ in (["light.test"], true) },
                injectedTurnOffLights: { _ in clocks.pass(wall: wall, steady: steady) },
                injectedRecord: { _ in }, client: house.client(config), store: house.store, wait: {}, clock: { clocks.now })
            #expect(house.services == ["lock/lock"] + (armed ? [arm] : []), "\(mode)")
            #expect(result.armed == armed, "\(mode)")
            #expect(result.locked, "\(mode): the limit is the Arm's only")
        }
    }

    /// With no lock, the first request reads the panel for the whole run, the second looks once more, the third is the
    /// Arm's own reading, and the fourth is the Arm.
    @Test("Held up in the Arm's own step: one Arm up to 15 s for the reading and 5 s after it, none later",
          arguments: [(3, 15.0, true), (3, 15.5, false), (4, 5, true), (4, 5.5, false)])
    func heldUpInTheArmsStep(request: Int, seconds: Double, armed: Bool) async {
        for (mode, arm) in Self.modes {
            let clocks = Clocks(), house = GoodnightTestHouse()
            let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test",
                                  lockId: "", garageId: "")
            let result = await GoodnightRuntime.run(
                config: GoodnightConfig(enabled: true, armMode: mode), haConfig: config, now: clocks.now.0,
                injectedFetchState: { _ in ([], true) }, injectedRecord: { _ in },
                client: house.client(config) { if clocks.request() == request { clocks.pass(wall: seconds, steady: seconds) } },
                store: house.store, wait: {}, clock: { clocks.now })
            #expect(house.services == (armed ? [arm] : []), "\(mode)")
            #expect(result.armed == armed, "\(mode)")
        }
    }
}
