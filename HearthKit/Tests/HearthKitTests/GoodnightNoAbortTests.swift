import Testing
import Foundation
@testable import HearthKit

/// Tests for Goodnight no-abort behavior by calling production `GoodnightRuntime.run()`
/// with injected lights and garage steps. The lock and alarm steps are the real ones (QA-216).
@Suite("Goodnight No-Abort Hotspot (Production Runtime)")
struct GoodnightNoAbortTests {

    private static func haConfig(doors: String = "[]") -> HaConfig {
        HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test",
                 lockId: "lock.test_door", doorIdsJson: doors)
    }

    // MARK: - No-Abort Hotspot Tests

    @Test("Lights failure does NOT skip lock or arm")
    func lightsFailureDoesNotSkipLockAndArm() async {
        let tracker = CallTracker()
        let house = GoodnightTestHouse()

        let result = await GoodnightRuntime.run(
            config: GoodnightConfig.default,
            haConfig: Self.haConfig(),
            now: Date(),
            injectedFetchState: { _ in
                (["light.living_room", "light.bedroom"], true)
            },
            injectedCloseCover: { _ in
                await tracker.recordCloseCover()
            },
            injectedTurnOffLights: { _ in
                await tracker.recordTurnOffLights()
                throw HaError("Lights offline")
            },
            injectedRecord: { _ in },
            client: house.client(Self.haConfig()),
            wait: {}
        )

        // All steps attempted
        let calls = await tracker.calls
        #expect(calls.closeCover == 0)  // No covers in plan
        #expect(calls.turnOffLights == 1)
        #expect(house.services == ["lock/lock", "alarm_control_panel/alarm_arm_night"])

        // Result flags reflect actual outcomes
        #expect(result.garagesClosed == true)  // No garages = success
        #expect(result.lightsOff == false)     // Lights threw
        #expect(result.locked == true)         // Lock succeeded
        #expect(result.armed == true)          // Arm succeeded
    }

    @Test("Garage failure does NOT skip lights, lock, or arm")
    func garageFailureDoesNotSkipRest() async {
        let tracker = CallTracker()
        let house = GoodnightTestHouse()

        let result = await GoodnightRuntime.run(
            config: GoodnightConfig.default,
            haConfig: Self.haConfig(doors: #"["cover.garage"]"#),
            now: Date(),
            injectedFetchState: { _ in
                (["light.living_room", "light.bedroom"], true)
            },
            injectedCloseCover: { _ in
                await tracker.recordCloseCover()
                throw HaError("Garage stuck")
            },
            injectedTurnOffLights: { _ in
                await tracker.recordTurnOffLights()
            },
            injectedRecord: { _ in },
            client: house.client(Self.haConfig()),
            wait: {}
        )

        // All steps attempted
        let calls = await tracker.calls
        #expect(calls.closeCover == 1)  // Garage was attempted
        #expect(calls.turnOffLights == 1)
        #expect(house.services == ["lock/lock", "alarm_control_panel/alarm_arm_night"])

        // Result flags reflect actual outcomes
        #expect(result.garagesClosed == false)  // Garage threw
        #expect(result.lightsOff == true)       // Lights succeeded
        #expect(result.locked == true)          // Lock succeeded
        #expect(result.armed == true)           // Arm succeeded
    }

    @Test("Multiple failures are recorded independently")
    func multipleFailuresRecordedIndependently() async {
        let tracker = CallTracker()
        let house = GoodnightTestHouse(refused: ["lock/lock", "alarm_control_panel/alarm_arm_night"])

        let result = await GoodnightRuntime.run(
            config: GoodnightConfig.default,
            haConfig: Self.haConfig(doors: #"["cover.garage"]"#),
            now: Date(),
            injectedFetchState: { _ in
                (["light.living_room", "light.bedroom"], true)
            },
            injectedCloseCover: { _ in
                await tracker.recordCloseCover()
                throw HaError("Garage stuck")
            },
            injectedTurnOffLights: { _ in
                await tracker.recordTurnOffLights()
                throw HaError("Lights offline")
            },
            injectedRecord: { _ in },
            client: house.client(Self.haConfig()),
            wait: {}
        )

        // All steps attempted
        let calls = await tracker.calls
        #expect(calls.closeCover == 1)
        #expect(calls.turnOffLights == 1)
        #expect(house.services == ["lock/lock", "alarm_control_panel/alarm_arm_night"])

        // All failures recorded
        #expect(result.garagesClosed == false)
        #expect(result.lightsOff == false)
        #expect(result.locked == false)
        #expect(result.armed == false)
    }

    @Test("All successes recorded correctly")
    func allSuccessesRecorded() async {
        let tracker = CallTracker()
        let house = GoodnightTestHouse()

        let result = await GoodnightRuntime.run(
            config: GoodnightConfig.default,
            haConfig: Self.haConfig(doors: #"["cover.garage"]"#),
            now: Date(),
            injectedFetchState: { _ in
                (["light.living_room", "light.bedroom"], true)
            },
            injectedCloseCover: { _ in
                await tracker.recordCloseCover()
            },
            injectedTurnOffLights: { _ in
                await tracker.recordTurnOffLights()
            },
            injectedRecord: { _ in },
            client: house.client(Self.haConfig()),
            wait: {}
        )

        // All steps attempted
        let calls = await tracker.calls
        #expect(calls.closeCover == 1)
        #expect(calls.turnOffLights == 1)
        #expect(house.services == ["lock/lock", "alarm_control_panel/alarm_arm_night"])

        // All successes recorded
        #expect(result.garagesClosed == true)
        #expect(result.lightsOff == true)
        #expect(result.locked == true)
        #expect(result.armed == true)
    }
}

// MARK: - Test Support

/// Thread-safe call tracker for mock closures.
private actor CallTracker {
    struct Calls {
        var closeCover = 0
        var turnOffLights = 0
    }

    private(set) var calls = Calls()

    func recordCloseCover() {
        calls.closeCover += 1
    }

    func recordTurnOffLights() {
        calls.turnOffLights += 1
    }
}
