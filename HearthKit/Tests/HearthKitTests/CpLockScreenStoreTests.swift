import Foundation
import Testing
@testable import HearthKit

/// The Lock Screen extension's App Group reader: it draws the brain's last answer (or the phone's
/// stored reading) with no network call, and says when it would need a read of its own.
@Suite("ChargePoint Lock Screen store")
struct CpLockScreenStoreTests {
    typealias F = CpBrainFixture
    static let config = HaConfig(baseUrl: "https://ha.example.invalid", token: "t", entityId: "alarm_control_panel.home")

    /// An App Group folder with Home Assistant signed in and, when `brain`, brain mode on.
    static func container(brain: Bool = true) throws -> (CpLockScreenStore, String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cplock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = CpLockScreenStore(container: url, defaultsSuite: "cplock-tests-\(UUID().uuidString)")
        let scope = try store.haState.saveConfig(config).scope
        if brain { _ = try store.modes.apply(probe: .present, configJson: nil, scope: scope, now: F.t0) }
        return (store, scope)
    }

    static func record(_ state: CpState?, scope: String, receivedAt: Date) -> CpBrainViewRecord {
        let display = state.map { F.iPhoneDisplay($0) } ?? CpBrainNotice.notReadYet(from: nil, checkedAt: receivedAt)
        return CpBrainViewRecord(scope: scope, brainNow: receivedAt, state: state, display: display, observedAt: receivedAt,
                                 requestedAt: receivedAt, receivedAt: receivedAt)
    }

    @Test("Brain mode: the brain's last answer is drawn, and a fresh one needs no read of its own")
    func brainAnswer() throws {
        let (store, scope) = try Self.container()
        let at = F.t0.addingTimeInterval(10)
        try store.views.apply(Self.record(F.state(.notQueued), scope: scope, receivedAt: at), since: nil, deviceNow: at)
        let read = store.read(now: at.addingTimeInterval(30))
        #expect(read.input.brainMode)
        #expect(cpLockPhase(read.input, now: at) == .notInLine(free: 12, total: 86, checkedAt: at))
        #expect(!read.needsOwnRead(now: at.addingTimeInterval(30)))
        #expect(read.needsOwnRead(now: at.addingTimeInterval(CpLockScreenStore.freshSeconds + 1)))
    }

    @Test("Brain mode with no answer yet: an honest notice, and a read of its own is due")
    func noAnswer() throws {
        let (store, _) = try Self.container()
        let read = store.read(now: F.t0)
        #expect(read.input.state == nil)
        #expect(read.input.display.bigAnswer == "Waiting")
        #expect(read.needsOwnRead(now: F.t0))
    }

    @Test("Signed out of Home Assistant: says so and never reads")
    func signedOutOfHomeAssistant() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cplock-\(UUID().uuidString)")
        let read = CpLockScreenStore(container: url, defaultsSuite: "cplock-tests-\(UUID().uuidString)").read(now: F.t0)
        #expect(read.input.state == nil)
        #expect(read.input.display.bigAnswer == "Sign in")
        #expect(!read.needsOwnRead(now: F.t0))
    }

    @Test("Phone mode: the stored reading, never a read of its own")
    func phoneMode() throws {
        let (store, _) = try Self.container(brain: false)
        let read = store.read(now: F.t0)
        #expect(!read.input.brainMode)
        #expect(!read.needsOwnRead(now: F.t0))
    }

    @Test("A failed read is kept as failed: the reading turns stale")
    func failedRead() throws {
        let (store, scope) = try Self.container()
        try store.views.apply(Self.record(F.state(.notQueued), scope: scope, receivedAt: F.t0), since: nil, deviceNow: F.t0)
        try store.views.markFailed(scope: scope, at: F.t0.addingTimeInterval(60))
        #expect(store.read(now: F.t0.addingTimeInterval(120)).input.readFailed)
    }

    @Test("The last session is kept across reads and cleared at Not in line")
    func sessionMemory() throws {
        let (store, scope) = try Self.container()
        let charge = CpCharging(sessionId: 1, powerKw: 7, energyKwh: 9.5, minutes: 60, canStop: true, seconds: 3600)
        try store.views.apply(Self.record(F.state(.notQueued, charging: charge), scope: scope, receivedAt: F.t0),
                              since: nil, deviceNow: F.t0)
        #expect(store.read(now: F.t0).input.session?.kwh == 9.5)
        let done = F.state(.inLine(place: nil, state: "PENDING_PLUG_OUT", stations: 4, offer: nil, auto: false))
        let later = F.t0.addingTimeInterval(600)
        try store.views.apply(Self.record(done, scope: scope, receivedAt: later), since: nil, deviceNow: later)
        #expect(store.read(now: later).input.session?.kwh == 9.5)
        let idle = F.t0.addingTimeInterval(1200)
        try store.views.apply(Self.record(F.state(.notQueued), scope: scope, receivedAt: idle), since: nil, deviceNow: idle)
        #expect(store.read(now: idle).input.session == nil)
    }

    @Test("The Lock Screen widget's kind is its own")
    func kind() {
        #expect(HearthAppGroup.cpLockWidgetKind == "com.rohit.hearth.chargepoint.lock")
        #expect(HearthAppGroup.cpLockWidgetKind != HearthAppGroup.chargePointWidgetKind)
    }
}
