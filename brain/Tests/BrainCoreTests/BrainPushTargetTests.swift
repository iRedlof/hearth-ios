import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Which phone a run started off the phone (the dashboard, Auto) is pushed to (0.2.8): the phone
/// that last sent a brain command, else the one that registered last. A new install registering
/// never takes the pushes from the phone in the owner's hand. A phone that has neither registered
/// nor sent a command for `PushBook.staleAfter` is forgotten.
@Suite struct BrainPushTargetTests {
    static let deviceC = "1b2c3d4e-5f60-4718-8a9b-0c1d2e3f7c3d"
    static let day: TimeInterval = 24 * 60 * 60

    static func phoneB(at date: Date = t0 + 1) -> PushDevice {
        PushFixtures.device(PushFixtures.deviceB, alert: PushFixtures.token("e"), start: PushFixtures.token("f", length: 160),
                            at: date)
    }

    static func phoneC(at date: Date) -> PushDevice {
        PushFixtures.device(deviceC, alert: PushFixtures.token("g"), start: PushFixtures.token("h", length: 160), at: date)
    }

    // MARK: - The off-phone target

    @Test func withNoCommandTheTargetIsThePhoneThatRegisteredLast() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        try await h.center.register(Self.phoneB())
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceB)
    }

    @Test func thePhoneThatLastSentACommandIsTheTarget() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        try await h.center.register(Self.phoneB())
        h.clock.advance(60)
        await h.center.noteCommand(from: PushFixtures.deviceA)
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceA)
        h.clock.advance(60)
        await h.center.noteCommand(from: PushFixtures.deviceB)
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceB, "the latest command wins")
    }

    /// The QA bug: a reinstall, a second phone or a simulator registering took every off-phone push.
    @Test func aNewInstallDoesNotStealFromThePhoneThatLastSentACommand() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        await h.center.noteCommand(from: PushFixtures.deviceA)
        h.clock.advance(3600)
        try await h.center.register(Self.phoneC(at: h.clock.now()))

        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceA)
        let again = try await h.restarted()
        #expect(await again.center.offPhoneDevice()?.deviceId == PushFixtures.deviceA, "kept across a restart")
    }

    @Test func aRegistrationAgainKeepsTheLastCommand() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        await h.center.noteCommand(from: PushFixtures.deviceA)
        let commanded = h.clock.now()
        h.clock.advance(60)
        try await h.center.register(Self.phoneB(at: h.clock.now()))
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.activity], at: h.clock.now()))

        let device = try #require(await h.center.device(PushFixtures.deviceA))
        #expect(device.lastCommandAt == commanded)
        #expect(device.lastRegisteredAt == h.clock.now())
        #expect(device.registeredAt == t0, "first registration kept")
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceA)
    }

    @Test func aCommandFromAnUnregisteredPhoneChangesNothing() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        await h.center.noteCommand(from: PushFixtures.deviceB)
        #expect(await h.center.status.devices == 1)
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceA)
    }

    @Test func theLastCommandIsKeptInTheOwnerOnlyTokenFile() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        await h.center.noteCommand(from: PushFixtures.deviceA)

        let path = h.file("push-tokens.json").path
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let text = try String(decoding: Data(contentsOf: h.file("push-tokens.json")), as: UTF8.self)
        #expect(text.contains("lastCommandAt"))
        let names = try FileManager.default.contentsOfDirectory(atPath: h.dir.path)
        #expect(names.filter { $0.hasPrefix("push") } == ["push-tokens.json"], "no other file to exclude from backups")
    }

    // MARK: - Pruning

    @Test func aPhoneSilentForThirtyDaysIsForgotten() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        try await h.center.register(Self.phoneB(at: t0))
        h.clock.advance(20 * Self.day)
        await h.center.noteCommand(from: PushFixtures.deviceB)
        h.clock.advance(11 * Self.day)

        #expect(await h.center.status.devices == 1)
        #expect(await h.center.device(PushFixtures.deviceA) == nil)
        #expect(await h.center.device(PushFixtures.deviceB) != nil, "its command was 11 days ago")
        #expect(!(await h.secrets.all()).contains(PushFixtures.alert), "its tokens are no longer secrets")
        #expect(h.logs.lines.contains { $0.contains("Forgot iPhone (…4f2a)") })
        let again = try await h.restarted()
        #expect(await again.center.device(PushFixtures.deviceA) == nil, "and it is gone from the file")
    }

    @Test func aRegistrationKeepsAPhone() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        h.clock.advance(20 * Self.day)
        try await h.center.register(PushFixtures.device(at: h.clock.now()))
        h.clock.advance(20 * Self.day)
        #expect(await h.center.device(PushFixtures.deviceA) != nil, "registered 20 days ago")
        h.clock.advance(11 * Self.day)
        #expect(await h.center.device(PushFixtures.deviceA) == nil)
        #expect(await h.center.offPhoneDevice() == nil)
    }

    /// A 0.2.7 file has no registration or command times beyond the first registration: the
    /// upgrade must not forget the owner's phone, which first registered long ago.
    @Test func anUpgradedBookIsNotForgotten() async throws {
        let h = try await PushHarness.make(start: t0 + 90 * Self.day)
        defer { h.cleanup() }
        let old = #"{"version":1,"devices":[{"deviceId":"\#(PushFixtures.deviceA)","environment":"production","#
            + #""scope":"\#(PushFixtures.scope)","alertToken":"\#(PushFixtures.alert)","activityTokens":[],"#
            + #""registeredAt":\#(t0.timeIntervalSinceReferenceDate)}]}"#
        _ = try OwnerOnlyFile.write(Data(old.utf8), to: h.file("push-tokens.json"))

        #expect(await h.center.status.devices == 1)
        h.clock.advance(29 * Self.day)
        let again = try await h.restarted()
        #expect(await again.center.status.devices == 1, "counted from the upgrade")
        again.clock.advance(2 * Self.day)
        #expect(await again.center.status.devices == 0)
    }

    /// A refusal that drops a phone's last token forgets the phone at once.
    @Test(arguments: [(410, "Unregistered"), (400, "BadDeviceToken"), (400, "DeviceTokenNotForTopic")])
    func aPhoneWhoseLastTokenIsRefusedIsForgotten(_ code: Int, _ reason: String) async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.saveKey(try PushFixtures.key())
        try await h.center.register(PushFixtures.device(start: nil))
        await h.center.noteCommand(from: PushFixtures.deviceA)
        h.apns.reply(.status(code, reason: reason))
        await h.center.enqueue(.alert(BrainPushSendTests.yourTurn, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()

        #expect(await h.center.device(PushFixtures.deviceA) == nil)
        #expect(await h.center.offPhoneDevice() == nil)
        #expect(await h.center.status.target == nil)
    }

    // MARK: - The snapshot's push.target

    @Test func theStatusNamesTheTargetByItsLastFour() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        #expect(await h.center.status.target == nil)
        try await h.center.register(PushFixtures.device())
        h.clock.advance(90)
        await h.center.noteCommand(from: PushFixtures.deviceA)
        try await h.center.register(Self.phoneB(at: h.clock.now() - 30))

        let target = try #require(await h.center.status.target)
        #expect(target == PushTarget(deviceId: "4f2a", lastSeenAt: h.clock.now()))
        #expect(await h.center.status.devices == 2)
    }

    // MARK: - A run started off the phone

    @Test func aNewInstallDoesNotStealADashboardRun() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device()])
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        h.clock.advance(3600)
        try await h.runtime.pushes.register(Self.phoneC(at: h.clock.now()))

        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        await h.runFor(31)
        let sent = await h.pushesSent()
        #expect(sent.count == 1)
        #expect(sent.first?.token == PushFixtures.start, "phone A's push-to-start, not the new install's")
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceA)
        #expect(h.logs.lines.contains { $0.contains("the phone that last sent a command") })
    }

    @Test func theSnapshotTargetIsTheRunsPhoneDuringARun() async throws {
        let h = try await BrainRunPushTests.phoneRun([BrainRunPushTests.phone, Self.phoneB()])
        defer { h.cleanup() }
        h.clock.advance(60)
        await h.runtime.pushes.noteCommand(from: PushFixtures.deviceB)

        let push = await h.runtime.snapshot().push
        #expect(push.target?.deviceId == "4f2a", "phone A joined the run")
        #expect(push.devices == 2)
    }
}
