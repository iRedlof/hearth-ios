import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-42 follow-ups (ruling, 2026-12-17). The owner's run of 2026-12-17 had no Live Activity from
/// 09:55 to 13:48 and the journal said nothing about it. Now:
/// - a Live Activity update or start the run wanted but the phone holds no token for is one
///   journal line, once per run state;
/// - each push registration is a line with the token counts, never a token;
/// - a priority-5 update says whether the charging numbers changed or only the "Checked" time.
@Suite struct BrainLiveSkipJournalTests {
    typealias R = BrainLiveReadsTests

    /// A phone with alerts only: no push-to-start token, no activity token (QA-02's phone).
    static let tokenless = PushFixtures.device(start: nil, activities: [])

    static func pushLines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries.filter { $0.kind == .push }
    }

    static func skips(_ h: RuntimeHarness) async -> [JournalEntry] {
        await pushLines(h).filter { $0.outcome == "skipped" && $0.push?.hasPrefix("live") == true }
    }

    @Test func aWidgetRunWithNoPushToStartTokenSaysSoOncePerState() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.tokenless])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: .widget).outcome == "finished")
        await h.runFor(120)
        var skips = await Self.skips(h)
        #expect(skips.count == 1, "\(skips.map { "\($0.phase ?? "") \($0.note ?? "")" })")
        #expect(skips.first?.note == "no push-to-start token" && skips.first?.push == "liveStart")
        #expect(skips.first?.phase == "in_line")
        // The same state read again and again: still one line.
        await h.runFor(600)
        #expect(await Self.skips(h).count == 1, "never a line per reading")
        // A new state: one more.
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        skips = await Self.skips(h)
        #expect(skips.map(\.phase) == ["in_line", "offer"])
        let view = JournalView(timeZone: losAngeles, secrets: [])
        let row = view.event(try #require(skips.first))
        #expect(row.text.hasPrefix("Live Activity start skipped · in line"), "\(row.text)")
        #expect(row.text.hasSuffix(" · no push-to-start token"), "\(row.text)")
        #expect(row.tone == "warn")
    }

    /// A run the phone started from the app gets its grace for the phone's own activity; past it,
    /// the brain would start one by push and says it has no push-to-start token.
    @Test func anAppRunWhosePhoneHasNoActivitySaysSoAfterTheGrace() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.tokenless])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join).outcome == "finished")
        await h.runtime.tick()
        #expect(await Self.skips(h).isEmpty, "within the grace the phone's own activity may still come")
        await h.runFor(120)
        let skips = await Self.skips(h)
        #expect(skips.count == 1)
        #expect(skips.first?.note == "no push-to-start token" && skips.first?.push == "liveStart")
    }

    @Test func aPhoneWithAnActivityIsNeverSkipped() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(600)
        #expect(await Self.skips(h).isEmpty)
    }

    @Test func eachRegistrationIsALineWithTheTokenCountsAndNoToken() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        let full = PushFixtures.device(activities: [PushFixtures.activity, PushFixtures.otherActivity],
                                       widget: PushFixtures.widget)
        try await h.setUpPushes([full])
        try await h.runtime.pushes.register(full) // the same again: still a line
        try await h.runtime.pushes.register(PushFixtures.device(alert: nil, start: nil, activities: []))
        await h.runtime.journal.flush()
        let lines = await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries.filter { $0.kind == .registration }
        #expect(lines.count == 3)
        #expect(lines[0].activityTokens == 2 && lines[0].pushToStartTokens == 1 && lines[0].widgetTokens == 1
            && lines[0].alertTokens == 1)
        #expect(lines[0].device == String(PushFixtures.deviceA.suffix(4)))
        #expect(lines[2].activityTokens == 0 && lines[2].pushToStartTokens == 0 && lines[2].alertTokens == 0)
        let text = try await APIHarness.over(h).test { client in
            try await client.execute(uri: "/v1/accounts/\(harnessAccount.rawValue)/events?limit=100", method: .get,
                                     headers: authorized()) { $0.text }
        }
        #expect(text.contains("iPhone …\(PushFixtures.deviceA.suffix(4)) registered · 2 Live Activity · push-to-start"))
        let dir = h.runtime.journal.directory
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined()
        for body in [files, text] {
            for secret in [PushFixtures.alert, PushFixtures.start, PushFixtures.activity, PushFixtures.otherActivity,
                           PushFixtures.widget, PushFixtures.deviceA] {
                #expect(!body.contains(secret), "a registration line holds a token or the install id")
            }
        }
    }

    @Test func aNumbersOnlyUpdateSaysTheChargingNumbersChanged() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = R.RisingDetail()
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        await h.runFor(31)
        _ = await R.liveUpdates(h)
        await h.runFor(160)
        _ = await R.liveUpdates(h)
        let sent = await Self.pushLines(h).filter { $0.push == "liveUpdate" && $0.outcome == "sent" && $0.priority == 5 }
        let last = try #require(sent.last)
        #expect(last.why == "charging numbers changed", "\(sent.map { $0.why ?? "" })")
    }

    /// Review minor (1): a numbers-only update APNs refuses keeps its reason on the failed line;
    /// the APNs reason is the note.
    @Test func aFailedNumbersOnlyUpdateKeepsItsReason() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        let detail = R.RisingDetail()
        detail.install(on: h.stub)
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        await h.runFor(31)
        _ = await R.liveUpdates(h)
        h.apns.reply(.status(400, reason: "BadRequest"))
        await h.runFor(160)
        _ = await R.liveUpdates(h)
        let failed = await Self.pushLines(h).filter { $0.push == "liveUpdate" && $0.outcome == "failed" }
        let line = try #require(failed.last)
        #expect(line.why == "charging numbers changed", "\(failed.map { $0.why ?? "" })")
        #expect(line.note?.hasPrefix("APNs 400") == true, "\(line.note ?? "")")
    }

    /// Review minor (2): the start branch journals its skip (a widget run, no push-to-start token),
    /// and an activity started by push whose token never comes is the update's "no activity
    /// token" (QA-03).
    @Test func aPushStartedActivityWhoseTokenNeverComesSaysNoActivityToken() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([PushFixtures.device(activities: [])]) // push-to-start, no activity
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join, via: .widget).outcome == "finished")
        await h.runFor(60)
        #expect(await h.pushesSent().contains { $0.token == PushFixtures.start }, "started by push")
        #expect(await Self.skips(h).isEmpty, "a start went: nothing skipped")
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(61)
        let skips = await Self.skips(h)
        #expect(skips.map(\.note) == ["no activity token"], "\(skips.map { $0.note ?? "" })")
        #expect(skips.first?.push == "liveUpdate" && skips.first?.phase == "offer")
    }

    @Test func flatNumbersRefreshSaysCheckedTime() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: R.detail(kwh: 4.0)))
        h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        await h.runFor(31)
        _ = await R.liveUpdates(h)
        await h.runFor(PushPolicy.refreshAfter + 200)
        _ = await R.liveUpdates(h)
        let refresh = await Self.pushLines(h).filter { $0.push == "liveUpdate" && $0.outcome == "sent" && $0.priority == 5 }
        #expect(!refresh.isEmpty)
        #expect(refresh.allSatisfy { $0.why == "checked time" }, "\(refresh.map { $0.why ?? "" })")
    }
}
