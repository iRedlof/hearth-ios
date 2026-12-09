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
        try await h.center.register(Self.phoneB(at: t0))
        h.clock.advance(20 * Self.day)
        try await h.center.register(PushFixtures.device(at: h.clock.now()))
        h.clock.advance(20 * Self.day)
        #expect(await h.center.device(PushFixtures.deviceA) != nil, "registered 20 days ago")
        #expect(await h.center.device(PushFixtures.deviceB) == nil)
        h.clock.advance(11 * Self.day)
        #expect(await h.center.device(PushFixtures.deviceA) != nil, "the last phone left is never forgotten")
    }

    @Test func theLastPhoneIsNeverForgotten() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        h.clock.advance(100 * Self.day)
        #expect(await h.center.status.devices == 1)
        #expect(await h.center.offPhoneDevice()?.deviceId == PushFixtures.deviceA)
    }

    /// When every phone is silent, the one seen last stays.
    @Test func whenAllAreSilentTheOneSeenLastStays() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        h.clock.advance(60)
        try await h.center.register(Self.phoneB(at: h.clock.now()))
        h.clock.advance(40 * Self.day)
        #expect(await h.center.status.devices == 1)
        #expect(await h.center.device(PushFixtures.deviceB) != nil)
    }

    @Test func theRunsPhoneIsNeverForgotten() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        try await h.center.register(Self.phoneB(at: t0))
        h.center.runPhone.set(PushFixtures.deviceA)
        h.clock.advance(31 * Self.day)
        await h.center.noteCommand(from: PushFixtures.deviceB)
        #expect(await h.center.device(PushFixtures.deviceA) != nil, "the run is still pushing to it")
        h.center.runPhone.set(nil)
        #expect(await h.center.device(PushFixtures.deviceA) == nil, "forgotten once the run is over")
    }

    /// A clock stepped back must not keep a phone forever or show a time to come.
    @Test func aTimeAheadOfTheClockIsBroughtBackToNow() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(at: t0 + 10 * Self.day))
        try await h.center.register(Self.phoneB(at: t0))
        #expect(await h.center.status(.device(PushFixtures.deviceA)).target?.lastSeenAt == t0)
        h.clock.advance(31 * Self.day)
        await h.center.noteCommand(from: PushFixtures.deviceB)
        #expect(await h.center.device(PushFixtures.deviceA) == nil, "31 days from now, not from the future time")
    }

    // MARK: - Eviction

    @Test func aFifthPhoneEvictsTheOneSeenLeastRecentlyButNeverTheRunsPhone() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        let ids = (0..<5).map { UUID(uuidString: "00000000-0000-4000-8000-00000000000\($0)")!.uuidString.lowercased() }
        for (index, id) in ids.prefix(4).enumerated() {
            try await h.center.register(PushFixtures.device(id, alert: PushFixtures.token(Character(String(index))),
                                                            start: nil, at: t0 + Double(index)))
        }
        h.center.runPhone.set(ids[0])
        h.clock.advance(60)
        await h.center.noteCommand(from: ids[1])
        try await h.center.register(PushFixtures.device(ids[4], alert: PushFixtures.token("4"), start: nil,
                                                        at: h.clock.now()))
        #expect(await h.center.device(ids[0]) != nil, "the run's phone, though first registered and seen least")
        #expect(await h.center.device(ids[1]) != nil, "it sent a command")
        #expect(await h.center.device(ids[2]) == nil, "seen least of the others")
        #expect(await h.center.status.devices == PushBook.maxDevices)
    }

    // MARK: - A reinstall

    /// A new install id with another phone's alert token is that phone reinstalled: it takes the
    /// phone's last command, and the old id goes.
    @Test func aReinstallIsTheSamePhone() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device(activities: [PushFixtures.activity]))
        try await h.center.register(Self.phoneB())
        h.clock.advance(60)
        await h.center.noteCommand(from: PushFixtures.deviceA)
        let commanded = h.clock.now()
        h.clock.advance(60)
        await h.center.noteCommand(from: PushFixtures.deviceB)
        h.clock.advance(60)
        await h.center.noteCommand(from: PushFixtures.deviceA)
        let latest = h.clock.now()
        h.clock.advance(3600)
        try await h.center.register(PushFixtures.device(Self.deviceC, start: PushFixtures.token("h", length: 160),
                                                        at: h.clock.now()))

        #expect(await h.center.device(PushFixtures.deviceA) == nil, "the old install is gone")
        let reinstall = try #require(await h.center.device(Self.deviceC))
        #expect(reinstall.lastCommandAt == latest, "the latest of its commands, not \(commanded)")
        #expect(await h.center.offPhoneDevice()?.deviceId == Self.deviceC)
        #expect(!(await h.secrets.all()).contains(PushFixtures.activity), "the old install's tokens are dead")
        #expect(h.logs.lines.contains { $0.contains("iPhone (…4f2a) is iPhone (…7c3d) now") })
    }

    // MARK: - Writes

    @Test func twoCommandsInARowWriteOnce() async throws {
        let h = try await PushHarness.make()
        defer { h.cleanup() }
        try await h.center.register(PushFixtures.device())
        try await h.center.register(Self.phoneB())
        let before = h.writes.count
        await h.center.noteCommand(from: PushFixtures.deviceA)
        h.clock.advance(60)
        await h.center.noteCommand(from: PushFixtures.deviceA)
        #expect(h.writes.count == before + 1)
        #expect(await h.center.device(PushFixtures.deviceA)?.lastCommandAt == h.clock.now(), "memory has the latest")

        await h.center.noteCommand(from: PushFixtures.deviceB)
        #expect(h.writes.count == before + 2, "a new latest phone is written")
        h.clock.advance(Self.day + 1)
        await h.center.noteCommand(from: PushFixtures.deviceB)
        #expect(h.writes.count == before + 3, "a stored time over a day old is written")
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
        let device = try #require(await again.center.device(PushFixtures.deviceA))
        #expect(device.lastRegisteredAt == t0 + 90 * Self.day, "written at the upgrade")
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

    @Test func aDashboardRunIsGivenItsPhoneWhenItStarts() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device(), Self.phoneB()])
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceA, "before any reading")
    }

    @Test func theRunsPhoneIsStillPushedAfterThirtyDays() async throws {
        let h = try await BrainRunPushTests.phoneRun([BrainRunPushTests.phone, Self.phoneB()])
        defer { h.cleanup() }
        h.clock.advance(31 * Self.day)
        await h.runtime.pushes.noteCommand(from: PushFixtures.deviceB)
        #expect(await h.runtime.pushes.device(PushFixtures.deviceA) != nil)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let sent = await h.pushesSent()
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.token == PushFixtures.activity || $0.token == PushFixtures.alert })
    }

    /// The run's phone unregistered: the run is given the off-phone choice, not left on nothing.
    @Test func aRunWhosePhoneIsGoneIsGivenAnother() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device(), Self.phoneB()])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.command(.join).outcome == "finished")
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceB)
        try await h.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, alert: nil, start: nil))
        await h.runFor(31)
        let sent = await h.pushesSent()
        #expect(sent.first?.token == PushFixtures.start, "phone A is pushed to start")
        #expect(await h.runtime.runRecord?.deviceId == PushFixtures.deviceA)
    }

    @Test func aReinstallTakesTheRunOver() async throws {
        let h = try await BrainRunPushTests.phoneRun([BrainRunPushTests.phone])
        defer { h.cleanup() }
        await h.runFor(31)
        let reinstallStart = PushFixtures.token("h", length: 160)
        try await h.runtime.pushes.register(PushFixtures.device(Self.deviceC, start: reinstallStart, at: h.clock.now()))
        let before = await h.pushesSent().count
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let sent = await h.pushesSent().dropFirst(before)
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.token == reinstallStart || $0.token == PushFixtures.alert }, "only the reinstall")
        #expect(sent.contains { $0.token == reinstallStart && $0.event == "start" }, "its activity is pushed to start")
        #expect(await h.runtime.runRecord?.deviceId == Self.deviceC)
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
