import Foundation
import Testing
@testable import HearthKit

/// QA-674, QA-675: Hearth's Alarm tile shows the real state after Goodnight and after every return.
@Suite struct HomeReturnTests {
    @Test func everyReturnReadsTheAlarmOnce() {
        var home = HomeReturn()
        for _ in 0..<2 {
            let isReturn = home.phaseChanged(active: false, hasReading: true)
            #expect(!isReturn)
            let isReturn2 = home.phaseChanged(active: false, hasReading: true)
            #expect(!isReturn2)
            let isReturn3 = home.phaseChanged(active: true, hasReading: true)
            #expect(isReturn3)
        }
    }

    @Test func aLaunchReadsOnlyOnce() {
        var home = HomeReturn()
        let isReturn = home.phaseChanged(active: true, hasReading: false)
        #expect(!isReturn)
    }

    @Test func aReadingFromABackgroundLaunchIsReadAgain() {
        var home = HomeReturn()
        let isReturn = home.phaseChanged(active: true, hasReading: true)
        #expect(isReturn)
    }

    /// Left before the first read ended: that read is from before the return.
    @Test func leavingDuringAReadStillReadsAgain() {
        var home = HomeReturn()
        _ = home.phaseChanged(active: false, hasReading: false)
        let isReturn = home.phaseChanged(active: true, hasReading: false)
        #expect(isReturn)
    }

    private static let checked = Date(timeIntervalSince1970: 1_000)

    /// The tile shows a state checked at `checked`.
    private static func showing() -> HomeAlarmReads {
        var reads = HomeAlarmReads()
        let first = reads.begin(.refresh, now: checked)
        let tookFirst = reads.takes(first, checkedAt: checked)
        #expect(tookFirst)
        return reads
    }

    @Test func aReturnShowsTheStateAsOldOnlyAfterSixtySeconds() {
        #expect(HomeAlarmReads.staysCurrent == 60)
        for (age, old) in [(0.0, false), (60, false), (60.1, true), (3_600, true), (-1, true)] {
            var reads = Self.showing()
            _ = reads.begin(.comingBack, now: Self.checked.addingTimeInterval(age))
            #expect(reads.awaiting == old, "\(age) s")
        }
    }

    /// A failed read leaves the earlier check's time, so the next return still counts from it.
    @Test func aFailedReadDoesNotMakeTheStateNewer() {
        var reads = Self.showing()
        let failed = reads.begin(.refresh, now: Self.checked.addingTimeInterval(50))
        let tookFailed = reads.takes(failed, checkedAt: Self.checked)
        #expect(tookFailed)
        _ = reads.begin(.comingBack, now: Self.checked.addingTimeInterval(70))
        #expect(reads.awaiting)
    }

    /// Goodnight changed the alarm, so its state is old however new; a quick return keeps that.
    @Test func afterGoodnightTheStateIsAlwaysOldUntilItsAnswer() {
        var reads = Self.showing()
        let goodnight = reads.begin(.goodnightEnded, now: Self.checked)
        #expect(reads.awaiting)
        let onReturn = reads.begin(.comingBack, now: Self.checked)
        #expect(reads.awaiting)
        let tookGoodnight = reads.takes(goodnight, checkedAt: Self.checked)
        #expect(!tookGoodnight)
        #expect(reads.awaiting)
        let tookOnReturn = reads.takes(onReturn, checkedAt: Self.checked)
        #expect(tookOnReturn)
        #expect(!reads.awaiting)
    }

    @Test(arguments: [0.0, 120])
    func anOldAnswerAfterAReturnIsDropped(age: TimeInterval) {
        var reads = Self.showing()
        let now = Self.checked.addingTimeInterval(age)
        let before = reads.begin(.refresh, now: now)
        let after = reads.begin(.comingBack, now: now)
        let tookBefore = reads.takes(before, checkedAt: now)
        #expect(!tookBefore)
        #expect(reads.awaiting == (age > 60), "a dropped answer doesn't end the wait")
        let tookAfter = reads.takes(after, checkedAt: now)
        #expect(tookAfter)
        #expect(!reads.awaiting)
    }

    /// A pull began a newer read, which was cancelled: the return's own answer still counts.
    @Test func aCancelledNewerReadDoesNotKeepTheTileOld() {
        var reads = Self.showing()
        let now = Self.checked.addingTimeInterval(120)
        let onReturn = reads.begin(.comingBack, now: now)
        _ = reads.begin(.refresh, now: now)
        let tookOnReturn = reads.takes(onReturn, checkedAt: now)
        #expect(tookOnReturn)
        #expect(!reads.awaiting)
    }

    @Test func aNewerAnswerEndsTheWaitAndTheOlderOneIsDropped() {
        var reads = Self.showing()
        let now = Self.checked.addingTimeInterval(120)
        let onReturn = reads.begin(.comingBack, now: now)
        let pull = reads.begin(.refresh, now: now)
        let tookPull = reads.takes(pull, checkedAt: now)
        #expect(tookPull)
        #expect(!reads.awaiting)
        let tookOnReturn = reads.takes(onReturn, checkedAt: now)
        #expect(!tookOnReturn)
    }

    /// The last state stays readable while the new read runs, but never as current.
    @Test func whileReadingTheLastStateIsShownAsOld() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let config = HaConfig(baseUrl: "https://example.invalid", token: "inert", entityId: "alarm_control_panel.home",
                              lockId: "lock.door", lockName: "Entrance")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HaStateStore(directory: directory, initialConfig: config, initialScope: "scope")
        _ = try store.merge([config.entityId: HaStateReading(entityID: config.entityId, json: """
            {"entity_id":"alarm_control_panel.home","state":"disarmed","attributes":{"supported_features":3}}
            """, checkedAt: now)], expectedScope: "scope")
        let context = try store.snapshot()
        let current = alarmStoredSnapshot(context, now: now)
        let shown = alarmAwaitingRead(context, now: now)
        #expect(!current.stale && !current.actions.isEmpty)
        #expect(shown.stale && shown.tone == .offline && shown.actions.isEmpty)
        #expect(shown.stateWord == current.stateWord && shown.checkedAt == current.checkedAt)
    }

    // MARK: - The app's side (not built by this package)

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The text from `start` up to the next `end`.
    private static func part(_ text: String, from start: String, to end: String) throws -> String {
        let from = try #require(text.range(of: start))
        let to = try #require(text.range(of: end, range: from.upperBound..<text.endIndex))
        return String(text[from.lowerBound..<to.lowerBound])
    }

    @Test func goodnightTellsHomeToReadTheAlarmAfterItsRun() throws {
        let text = try Self.source("Shared/RunGoodnightIntent.swift")
        let after = try Self.part(text, from: "await GoodnightRuntime.run(", to: "// Build a summary")
        #expect(after.contains("RefreshSignal.shared.alarmChanged()"))
        let home = try Self.source("Hearth/Home/HomeView.swift")
        #expect(home.contains(".onChange(of: refreshSignal.alarmTick) { rereadAlarm(.goodnightEnded) }"))
    }

    @Test func aReturnReadsAtOnceAndShowsTheOldStateAsOldMeanwhile() throws {
        let text = try Self.source("Hearth/Home/HomeView.swift")
        let back = try Self.part(text, from: ".onChange(of: scenePhase)", to: "\n        }\n")
        #expect(back.contains("hasReading: alarm != nil)") && back.contains("rereadAlarm(.comingBack)"))
        #expect(!back.contains("CpBrain"), "never behind the plug counts")
        let read = try Self.part(text, from: "private func rereadAlarm(", to: "\n    }\n")
        let mark = try #require(read.range(of: "alarmAwaiting = AlarmLiveSnapshot.awaitingRead()"))
        let fetch = try #require(read.range(of: "AlarmLiveSnapshot.fetch(now: now)"))
        #expect(mark.lowerBound < fetch.lowerBound)
        #expect(read.contains("alarmReads.begin(reason, now: now)"))
        #expect(text.contains("alarm.stale || alarmReads.awaiting ? \"Stale data\""))
        #expect(text.contains(".alarm(alarmReads.awaiting ? alarmAwaiting ?? alarm : alarm)"))
    }

    /// The rule is tested above; here, that every answer goes through it.
    @Test func everyAnswerGoesThroughTheRule() throws {
        let text = try Self.source("Hearth/Home/HomeView.swift")
        let take = try Self.part(text, from: "private func takeAlarm(", to: "\n    }\n")
        #expect(take.contains("guard alarmReads.takes(read, checkedAt: AlarmLiveSnapshot.lastCheck()) else { return }"))
        #expect(text.components(separatedBy: " alarm = ").count == 2, "only takeAlarm sets the tile")
        #expect(text.contains("takeAlarm(snapshot, from: alarmRead)"))
    }

    /// The extra read is a read: it sends no command and asks for no further read.
    @Test func theExtraReadSendsNothingAndStartsNoLoop() throws {
        let text = try Self.source("Hearth/Home/HomeView.swift")
        let read = try Self.part(text, from: "private func rereadAlarm(", to: "private func load()")
        let fetch = try Self.source("Shared/AlarmLiveSnapshot.swift")
        for word in ["bump()", "alarmChanged()", "callService", "AlarmActionRuntime", "reloadTimelines", "reloadAllTimelines"] {
            #expect(!read.contains(word) && !fetch.contains(word), "\(word)")
        }
    }
}
