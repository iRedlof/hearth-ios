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
        let tookFirst = reads.takes(first, checkedAt: checked, failed: false)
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
        let tookFailed = reads.takes(failed, checkedAt: Self.checked, failed: true)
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
        let tookGoodnight = reads.takes(goodnight, checkedAt: Self.checked, failed: false)
        #expect(!tookGoodnight)
        #expect(reads.awaiting)
        let tookOnReturn = reads.takes(onReturn, checkedAt: Self.checked, failed: false)
        #expect(tookOnReturn)
        #expect(!reads.awaiting)
    }

    @Test(arguments: [0.0, 120])
    func anOldAnswerAfterAReturnIsDropped(age: TimeInterval) {
        var reads = Self.showing()
        let now = Self.checked.addingTimeInterval(age)
        let before = reads.begin(.refresh, now: now)
        let after = reads.begin(.comingBack, now: now)
        let tookBefore = reads.takes(before, checkedAt: now, failed: false)
        #expect(!tookBefore)
        #expect(reads.awaiting == (age > 60), "a dropped answer doesn't end the wait")
        let tookAfter = reads.takes(after, checkedAt: now, failed: false)
        #expect(tookAfter)
        #expect(!reads.awaiting)
    }

    /// A pull began a newer read, which was cancelled: the return's own answer still counts.
    @Test func aCancelledNewerReadDoesNotKeepTheTileOld() {
        var reads = Self.showing()
        let now = Self.checked.addingTimeInterval(120)
        let onReturn = reads.begin(.comingBack, now: now)
        _ = reads.begin(.refresh, now: now)
        let tookOnReturn = reads.takes(onReturn, checkedAt: now, failed: false)
        #expect(tookOnReturn)
        #expect(!reads.awaiting)
    }

    @Test func aNewerAnswerEndsTheWaitAndTheOlderOneIsDropped() {
        var reads = Self.showing()
        let now = Self.checked.addingTimeInterval(120)
        let onReturn = reads.begin(.comingBack, now: now)
        let pull = reads.begin(.refresh, now: now)
        let tookPull = reads.takes(pull, checkedAt: now, failed: false)
        #expect(tookPull)
        #expect(!reads.awaiting)
        let tookOnReturn = reads.takes(onReturn, checkedAt: now, failed: false)
        #expect(!tookOnReturn)
    }

    /// QA-679: while a card's own step runs, a read gets the stored state without asking.
    @Test func anAnswerOlderThanItsReadDoesNotEndTheWait() {
        for reason in [HomeAlarmReads.Reason.comingBack, .goodnightEnded] {
            var reads = Self.showing()
            let start = Self.checked.addingTimeInterval(120)
            let held = reads.begin(reason, now: start)
            let tookHeld = reads.takes(held, checkedAt: start.addingTimeInterval(-0.1), failed: false)
            #expect(tookHeld)
            #expect(reads.awaiting)
            // The step is over: read once more, and this time the alarm was asked.
            let later = start.addingTimeInterval(40)
            let again = reads.begin(.comingBack, now: later)
            #expect(reads.awaiting)
            let tookAgain = reads.takes(again, checkedAt: later, failed: false)
            #expect(tookAgain)
            #expect(!reads.awaiting)
        }
    }

    /// A quick return leaves the look alone, but a held answer is old, however new.
    @Test func aHeldReadOnAQuickReturnTurnsTheStateOld() {
        var reads = Self.showing()
        let held = reads.begin(.comingBack, now: Self.checked.addingTimeInterval(10))
        #expect(!reads.awaiting)
        let tookHeld = reads.takes(held, checkedAt: Self.checked, failed: false)
        #expect(tookHeld)
        #expect(reads.awaiting)
    }

    /// Hearth was not running when the garage was tapped on the card.
    @Test func aLaunchDuringAStepShowsTheStoredStateAsOld() {
        var reads = HomeAlarmReads()
        let first = reads.begin(.refresh, now: Self.checked.addingTimeInterval(5))
        let tookFirst = reads.takes(first, checkedAt: Self.checked, failed: false)
        #expect(tookFirst)
        #expect(reads.awaiting)
    }

    @Test func aLaunchWithNoStepShowsItsAnswerAsCurrent() {
        #expect(!Self.showing().awaiting)
    }

    /// A pull while a step runs, with no return before it.
    @Test func aPullDuringAStepShowsTheStoredStateAsOld() {
        var reads = Self.showing()
        let pull = reads.begin(.refresh, now: Self.checked.addingTimeInterval(20))
        #expect(!reads.awaiting)
        let tookPull = reads.takes(pull, checkedAt: Self.checked, failed: false)
        #expect(tookPull)
        #expect(reads.awaiting)
    }

    /// Two reads at once, and the step began between them: only the second was held back.
    @Test func eachAnswerIsMeasuredByItsOwnRead() {
        var reads = Self.showing()
        let start = Self.checked.addingTimeInterval(20)
        let first = reads.begin(.refresh, now: start)
        let second = reads.begin(.refresh, now: start.addingTimeInterval(2))
        let tookFirst = reads.takes(first, checkedAt: start, failed: false)
        #expect(tookFirst)
        #expect(!reads.awaiting)
        let tookSecond = reads.takes(second, checkedAt: start, failed: false)
        #expect(tookSecond)
        #expect(reads.awaiting)
    }

    /// A failed answer says itself that it is old, so nothing more is owed.
    @Test func aFailedAnswerEndsTheWait() {
        var reads = Self.showing()
        let failed = reads.begin(.goodnightEnded, now: Self.checked.addingTimeInterval(120))
        let tookFailed = reads.takes(failed, checkedAt: Self.checked, failed: true)
        #expect(tookFailed)
        #expect(!reads.awaiting)
    }

    /// A read held back at `start`, as while a card's step runs.
    private static func hold(_ reads: inout HomeAlarmReads, at start: Date) {
        let read = reads.begin(.comingBack, now: start)
        let took = reads.takes(read, checkedAt: checked, failed: false)
        #expect(took)
        #expect(reads.awaiting)
    }

    @Test func theReadAfterAStepIsNeverALoop() {
        var reads = Self.showing()
        let ended = HaStoreSnapshot(config: nil, scope: "scope", alarmRevision: "a", doorActionRevision: "1")
        Self.hold(&reads, at: Self.checked.addingTimeInterval(10))
        let first = reads.readsAgain(after: ended)
        #expect(first)
        // Its answer is old again, though nothing new was sent: no further read, and never as current.
        for seconds in [20.0, 30, 40] {
            Self.hold(&reads, at: Self.checked.addingTimeInterval(seconds))
            let another = reads.readsAgain(after: ended)
            #expect(!another)
            #expect(reads.awaiting)
        }
        // A newer command held it back: one more read after that one.
        for newer in [HaStoreSnapshot(config: nil, scope: "scope", alarmRevision: "a", doorActionRevision: "2"),
                      HaStoreSnapshot(config: nil, scope: "scope", alarmRevision: "b", doorActionRevision: "2")] {
            let more = reads.readsAgain(after: newer)
            #expect(more)
            let another = reads.readsAgain(after: newer)
            #expect(!another)
        }
    }

    /// Nothing ever confirms the step: the store ends it at its time limit, then one read follows.
    @Test(arguments: [true, false])
    func aStepThatNeverConfirmsIsFollowedByOneRead(garage: Bool) throws {
        var config = HaConfig(baseUrl: "https://example.invalid", token: "inert", entityId: "alarm_control_panel.home",
                              lockId: "lock.door", lockName: "Entrance")
        config.doorIdsJson = "[\"cover.garage\"]"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HaStateStore(directory: directory, initialConfig: config, initialScope: "scope")
        let before = try store.snapshot()
        let begun = try garage
            ? store.beginDoorOperation(expectedScope: "scope", expectedRevision: before.doorActionRevision,
                                           entityID: "cover.garage", action: "close", now: Self.checked)
            : store.beginAlarmOperation(expectedScope: "scope", expectedRevision: before.alarmRevision,
                                            entityID: "lock.door", action: "lock", now: Self.checked)
        _ = try #require(begun)
        func stepRuns(after seconds: TimeInterval) throws -> Bool {
            let now = Self.checked.addingTimeInterval(seconds)
            _ = try store.expireDoorOperation(now: now)
            let context = try store.expireAlarmOperation(now: now)
            return context.doorOperation?.pending == true || context.alarmOperation?.pending == true
        }
        var reads = Self.showing()
        Self.hold(&reads, at: Self.checked.addingTimeInterval(5))
        let runsAtFirst = try stepRuns(after: 5)
        #expect(runsAtFirst)
        let runsAfterItsLimit = try stepRuns(after: 120)
        #expect(!runsAfterItsLimit)
        let ended = try store.snapshot()
        let follows = reads.readsAgain(after: ended)
        #expect(follows)
        let later = Self.checked.addingTimeInterval(121)
        let read = reads.begin(.comingBack, now: later)
        let took = reads.takes(read, checkedAt: later, failed: false)
        #expect(took)
        #expect(!reads.awaiting)
        let another = reads.readsAgain(after: ended)
        #expect(!another)
    }

    private static let config = HaConfig(baseUrl: "https://example.invalid", token: "inert",
                                         entityId: "alarm_control_panel.home", lockId: "lock.door", lockName: "Entrance")

    /// A store whose alarm was checked at `checked`.
    private static func checkedStore(_ directory: URL) throws -> HaStateStore {
        let store = HaStateStore(directory: directory, initialConfig: config, initialScope: "scope")
        _ = try store.merge([config.entityId: HaStateReading(entityID: config.entityId, json: """
            {"entity_id":"alarm_control_panel.home","state":"disarmed","attributes":{"supported_features":3}}
            """, checkedAt: checked)], expectedScope: "scope")
        return store
    }

    /// QA-684: last checked 20 minutes before Hearth is opened during a card's step.
    @Test func aStateOnlyOldByAgeIsReadOnceMoreAfterTheStep() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Self.checkedStore(directory)
        let opened = Self.checked.addingTimeInterval(20 * 60)
        let begun = try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: store.snapshot().alarmRevision,
                                                  entityID: "lock.door", action: "lock", now: opened.addingTimeInterval(-5))
        let running = try #require(begun)
        let shown = alarmStoredSnapshot(running, now: opened)
        #expect(shown.stale, "never as current")
        let failed = alarmAnswerFailed(shown)
        #expect(!failed)
        var reads = HomeAlarmReads()
        let held = reads.begin(.refresh, now: opened)
        let tookHeld = reads.takes(held, checkedAt: Self.checked, failed: failed)
        #expect(tookHeld)
        #expect(reads.awaiting)
        let ended = try store.expireAlarmOperation(now: opened.addingTimeInterval(120))
        #expect(ended.alarmOperation?.pending != true)
        let follows = reads.readsAgain(after: ended)
        #expect(follows)
        // Held again though nothing new was sent: still old, and no further read.
        let again = reads.begin(.comingBack, now: opened.addingTimeInterval(121))
        let tookAgain = reads.takes(again, checkedAt: Self.checked, failed: failed)
        #expect(tookAgain)
        let another = reads.readsAgain(after: ended)
        #expect(!another)
    }

    /// QA-685: the clock was set back an hour during the step, so its start is still to come and the
    /// store doesn't end it. The wait ends all the same; the state stays old and nothing is read.
    @Test func theWaitForAStepEndsThoughTheClockWasSetBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Self.checkedStore(directory)
        let start = Self.checked.addingTimeInterval(3_600)
        let begun = try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: store.snapshot().alarmRevision,
                                                  entityID: "lock.door", action: "lock", now: start)
        let operation = try #require(begun?.alarmOperation)
        var reads = Self.showing()
        Self.hold(&reads, at: Self.checked.addingTimeInterval(5))
        var looks = 0, sleeps = 0
        let seen = await alarmStepsEnded(look: {
            looks += 1
            guard let context = try? store.expireAlarmOperation(now: Self.checked.addingTimeInterval(Double(looks))) else { return .unreadable }
            return context.alarmOperation?.pending == true ? .running : .ended(context)
        }, sleep: {
            sleeps += 1
            if sleeps > 300 { throw CancellationError() } // Without a limit it would never end.
        })
        #expect(looks == 120)
        let follows = reads.readsAgain(after: seen)
        #expect(!follows)
        #expect(reads.awaiting, "never as current")
        let left = try store.snapshot().alarmOperation
        #expect(left?.id == operation.id && left?.pending == true, "nothing sent, nothing ended")
    }

    @Test func theWaitEndsWithTheStep() async {
        let context = HaStoreSnapshot(config: nil, scope: "scope", alarmRevision: "a", doorActionRevision: "1")
        for end in [AlarmStepLook.ended(context), .unreadable] {
            var reads = Self.showing()
            Self.hold(&reads, at: Self.checked.addingTimeInterval(5))
            var looks = 0
            let seen = await alarmStepsEnded(look: { looks += 1; return looks < 3 ? .running : end }, sleep: {})
            #expect(looks == 3)
            let follows = reads.readsAgain(after: seen)
            #expect(follows)
        }
    }

    /// An error stays a failure, whatever the state's age; so do no setup and no answer at all.
    @Test(arguments: [10.0, 1_200.0])
    func aFailedAnswerStaysAFailure(age: TimeInterval) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Self.checkedStore(directory)
        let now = Self.checked.addingTimeInterval(age)
        let merged = try store.merge([:], expectedScope: "scope", failures: [Self.config.entityId: "No connection"], checkedAt: now)
        let context = try #require(merged)
        #expect(alarmAnswerFailed(alarmStoredSnapshot(context, now: now)))
        #expect(alarmAnswerFailed(AlarmFetchResult(setup: true).snapshot(now: now)))
        #expect(alarmAnswerFailed(nil))
    }

    @Test func aFreshAnswerIsNoFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = try Self.checkedStore(directory).snapshot()
        #expect(!alarmAnswerFailed(alarmStoredSnapshot(context, now: Self.checked)))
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
        let after = try Self.part(text, from: "await GoodnightRuntime.run(", to: "return .result(dialog: \"\\(result.closing)\")")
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
        #expect(take.contains("guard alarmReads.takes(read, checkedAt: AlarmLiveSnapshot.lastCheck(), failed: alarmAnswerFailed(snapshot)) else { return }"))
        #expect(text.components(separatedBy: " alarm = ").count == 2, "only takeAlarm sets the tile")
        #expect(text.contains("takeAlarm(snapshot, from: alarmRead)"))
    }

    @Test func aHeldReadIsFollowedByOneReadWhenTheStepIsOver() throws {
        let text = try Self.source("Hearth/Home/HomeView.swift")
        let take = try Self.part(text, from: "private func takeAlarm(", to: "\n    }\n")
        // Drawn as old even when no return drew it so before: a launch, or a pull.
        #expect(take.contains("""
                    guard alarmReads.awaiting else { return }
                    alarmAwaiting = AlarmLiveSnapshot.awaitingRead()
                    readAlarmAfterStep()
            """))
        let after = try Self.part(text, from: "private func readAlarmAfterStep()", to: "\n    }\n")
        #expect(after.contains("guard alarmFollowUp == nil else { return }"))
        // Remembered from before the read, so a command begun during it gets its own read later.
        let wait = try #require(after.range(of: "let ended = await AlarmLiveSnapshot.stepsEnded()"))
        let read = try #require(after.range(of: "if alarmReads.readsAgain(after: ended) { rereadAlarm(.comingBack) }"))
        #expect(wait.lowerBound < read.lowerBound)
        // One look at the store ends a step past its time limit, and is itself what is remembered.
        let steps = try Self.part(Self.source("Shared/AlarmLiveSnapshot.swift"),
                                  from: "static func stepsEnded()", to: "\n    }\n")
        #expect(steps.contains("await alarmStepsEnded(look: {"))
        #expect(steps.contains("guard let context = try? HaConfigStore.alarmContext() else { return .unreadable }"))
        #expect(steps.contains("return context.alarmOperation?.pending == true || garageCommandPending(context) ? .running : .ended(context)"))
    }

    /// The extra read is a read: it sends no command and asks for no further read.
    @Test func theExtraReadSendsNothingAndStartsNoLoop() throws {
        let text = try Self.source("Hearth/Home/HomeView.swift")
        let read = try Self.part(text, from: "private func rereadAlarm(", to: "private func load()")
        // The one thing taken from the runtime is the note for Routines of an Arm or Disarm this read has confirmed: a line in the history, no more.
        let allowed = "AlarmActionRuntime.note(operation)", source = try Self.source("Shared/AlarmLiveSnapshot.swift")
        #expect(source.components(separatedBy: allowed).count == 2)
        let fetch = source.replacingOccurrences(of: allowed, with: "")
        let note = try Self.part(Self.source("Shared/AlarmActionRuntime.swift"), from: "static func note(", to: "\n    }\n")
        #expect(note.split(whereSeparator: \.isWhitespace).joined(separator: " ") == "static func note(_ operation: AlarmOperation) { "
            + "ActionHistoryStore.record(ActionHistoryRecord(timestamp: .now, entityIDs: [operation.entityID], "
            + "sourceKey: \"alarm.\\(operation.action)\"), now: .now)")
        for word in ["bump()", "alarmChanged()", "callService", "AlarmActionRuntime", "reloadTimelines", "reloadAllTimelines"] {
            #expect(!read.contains(word) && !fetch.contains(word), "\(word)")
        }
    }
}
