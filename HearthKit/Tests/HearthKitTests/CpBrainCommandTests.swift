import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// Commands through Hearth Brain (plan Task 4): in brain mode every ChargePoint command from the
/// app, the widget, the Live Activity and Shortcuts goes to `POST /api/hearth_brain/command`,
/// its outcome is read back from the snapshot, and nothing ever reaches ChargePoint or the
/// phone's own Auto.
@Suite struct CpBrainCommandTests {
    private typealias F = CpBrainFixture
    private static let scope = CpBrainFixture.scope
    private static let t0 = CpBrainFixture.t0
    private static let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    /// The offer the brain's snapshot names while `F.offered` shows.
    static let offerTarget = HaBrainTarget(phase: "ACCEPT_PENDING", stationIds: .value([101, 102, 103, 104]),
                                                   deviceId: .value(101), port: .value(1),
                                                   startMs: .value(1_799_999_985_000))

    // MARK: - Mapping

    @Test(arguments: [
        ("join", "join", nil, false), ("leave", "leave", nil, false), ("accept", "accept", nil, true),
        ("snooze", "snooze", 60, true), ("unsnooze", "rejoin", nil, true), ("rejoin", "rejoin", nil, true),
        ("still", "still", nil, true), ("done", "done", nil, true),
    ] as [(String, String, Int?, Bool)])
    func everyCommandMapsToItsBrainWord(name: String, word: String, minutes: Int?, takesTarget: Bool) throws {
        let request = try #require(CpBrainCommandRequest.action(name))
        #expect(request.word == word)
        #expect(request.minutes == minutes)
        #expect(request.takesTarget == takesTarget)
    }

    @Test func snoozeIsTheStandardHourInMinutes() throws {
        #expect(try #require(CpBrainCommandRequest.action("snooze")).minutes == CP_AUTO_SNOOZE_SECONDS / 60)
    }

    /// I1: Join + Auto is two steps, `join` then `autoOn`; resuming is `autoOn` alone.
    @Test(arguments: [("join", ["join", "autoOn"]), ("resume", ["autoOn"]), ("pause", ["autoOff"])])
    func autoMapsToItsSteps(desired: String, words: [String]) throws {
        let steps = try #require(CpBrainCommandRequest.autoSteps(desired))
        #expect(steps.map(\.word) == words)
        #expect(steps.allSatisfy { $0.minutes == nil && !$0.takesTarget }, "Auto names no offer")
    }

    @Test func joinThenAutoOnWaitsForTheJoinToFinish() async throws {
        let calls = FakeBrain(polls: [running(), outcome("finished"), outcome("finished")])
        let steps = try #require(CpBrainCommandRequest.autoSteps("join"))
        let result = await CpBrainCommandRun.runSteps(steps, calls: calls.calls, requestId: { Self.requestId },
                                                      sleep: { _ in })
        #expect(result == .done)
        #expect(await calls.sent.map(\.word) == ["join", "autoOn"])
        #expect(await calls.polls == 3, "autoOn goes only after join's row finished")
    }

    @Test func aFailedJoinNeverArmsAuto() async throws {
        let calls = FakeBrain(polls: [outcome("failed", note: "ChargePoint refused the join")])
        let steps = try #require(CpBrainCommandRequest.autoSteps("join"))
        let result = await CpBrainCommandRun.runSteps(steps, calls: calls.calls, requestId: { Self.requestId },
                                                      sleep: { _ in })
        #expect(result == .failed("ChargePoint refused the join"))
        #expect(await calls.sent.map(\.word) == ["join"])
    }

    @Test(arguments: ["open", "legacy", "resume", "", "Accept"])
    func openAndOthersHaveNoBrainWord(name: String) {
        #expect(CpBrainCommandRequest.action(name) == nil)
    }

    @Test func requestIdsAreLowercaseVersion4() throws {
        let id = CpBrainCommandRequest.newRequestId()
        #expect(id == id.lowercased())
        let uuid = try #require(UUID(uuidString: id))
        #expect(uuid.uuidString.lowercased() == id)
        let versionDigit = id[id.index(id.startIndex, offsetBy: 14)]
        #expect(versionDigit == "4")
        #expect(CpBrainCommandRequest.newRequestId() != id)
    }

    // MARK: - Acknowledgement

    @Test func finishedIsDone() async {
        let calls = FakeBrain(polls: [running(), outcome("finished")])
        let result = await run(.action("accept")!, calls: calls)
        #expect(result == .done)
        #expect(await calls.polls == 2)
    }

    @Test func failedShowsItsNote() async {
        let calls = FakeBrain(polls: [outcome("failed", note: "ChargePoint said no")])
        #expect(await run(.action("accept")!, calls: calls) == .failed("ChargePoint said no"))
    }

    @Test func droppedShowsItsNote() async {
        let calls = FakeBrain(polls: [running(), running(), outcome("dropped", note: "Brain restarted")])
        #expect(await run(.action("leave")!, calls: calls) == .failed("Brain restarted"))
    }

    @Test func anEndedRequestWithNoNoteSaysItCouldNotBeDone() async {
        let calls = FakeBrain(polls: [outcome("failed", note: nil)])
        #expect(await run(.action("accept")!, calls: calls) == .failed(CpBrainCommandText.notDone))
    }

    /// I2: a note carrying a number (an HTTP code, an id) is never shown as written.
    @Test(arguments: ["ChargePoint answered 503", "HTTP 409 from ChargePoint", "Error 1"])
    func aNoteWithADigitIsNeverShown(note: String) async {
        let calls = FakeBrain(polls: [outcome("failed", note: note)])
        #expect(await run(.action("accept")!, calls: calls) == .failed(CpBrainCommandText.notDone))
    }

    /// I4: one deadline bounds the whole command, a slow POST included.
    /// The POST never answers (an hour): the run ends at its 0.3 s deadline, the POST cancelled
    /// (ordering, not wall-clock time).
    @Test(.timeLimit(.minutes(1)))
    func aSlowCommandCallStillEndsAtTheDeadline() async {
        let cut = Lines()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in
            do { try await Task.sleep(for: .seconds(3600)) } catch { cut.add("cancelled"); throw error }
            return .accepted(requestId: Self.requestId)
        }, snapshotJson: { Data() })
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.requestId,
                                                 calls: calls, window: 0.3)
        #expect(result == .failed(CpBrainCommandText.timeout))
        #expect(cut.all == ["cancelled"], "the deadline ended the POST, not its answer")
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowSnapshotReadStillEndsAtTheDeadline() async {
        let cut = Lines()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in .accepted(requestId: Self.requestId) },
                                        snapshotJson: {
            do { try await Task.sleep(for: .seconds(3600)) } catch { cut.add("cancelled"); throw error }
            return Data()
        })
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.requestId,
                                                 calls: calls, window: 0.5, sleep: { _ in })
        #expect(result == .failed(CpBrainCommandText.timeout))
        #expect(cut.all.contains("cancelled"), "the deadline ended the read, not its answer")
    }

    @Test func theDeadlineIsFifteenSeconds() {
        #expect(CpBrainCommandRun.ackWindow == 15)
        #expect(CpBrainCommandRun.pollInterval == 1)
    }

    /// M1: a cancelled command stops polling at once.
    @Test func aCancelledRunStopsPolling() async {
        let calls = FakeBrain(polls: Array(repeating: running(), count: 10_000))
        let task = Task {
            await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.requestId, calls: calls.calls,
                                        sleep: { _ in await Task.yield() })
        }
        task.cancel()
        _ = await task.value
        #expect(await calls.polls < 10_000, "stopped polling, not run through every poll")
    }

    /// I5: a POST whose answer was lost may still have reached the brain: its row is looked for.
    @Test func aLost202IsLookedForInTheSnapshot() async {
        let calls = FakeBrain(reply: .failure(HaError("The network connection was lost.")),
                              polls: [running(), outcome("finished")])
        #expect(await run(.action("join")!, calls: calls) == .done)
    }

    @Test func aLost202NeverSeenIsTheTimeout() async {
        let calls = FakeBrain(reply: .failure(HaError("The network connection was lost.")), polls: [])
        let clock = FakeClock(Self.t0)
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.requestId,
                                                 calls: calls.calls, clock: { clock.now }, sleep: { clock.advance($0) })
        #expect(result == .failed(CpBrainCommandText.timeout))
        #expect(await calls.polls == 15)
    }

    @Test func aRefusedBrainIsNotPolled() async {
        let calls = FakeBrain(reply: .failure(HaError(HaBrainText.unreachable, code: 503)), polls: [outcome("finished")])
        #expect(await run(.action("join")!, calls: calls) == .failed(HaBrainText.unreachable))
        #expect(await calls.polls == 0)
    }

    /// A request the brain never shows is given up on at 15 s (`ackWindow`). One it shows running
    /// is waited on longer (`CpBrainSlowCommandTests`).
    @Test func noOutcomeIn15SecondsIsTheTimeout() async {
        let calls = FakeBrain(polls: Array(repeating: #"{"requests":[]}"#, count: 40))
        let clock = FakeClock(Self.t0)
        let result = await CpBrainCommandRun.run(.action("accept")!, target: Self.offerTarget, requestId: Self.requestId,
                                                 calls: calls.calls, clock: { clock.now }, sleep: { clock.advance($0) })
        #expect(result == .failed(CpBrainCommandText.timeout))
        #expect(CpBrainCommandText.timeout == "Hearth Brain didn’t answer — check the ChargePoint app")
        #expect(await calls.polls == 15, "every 1 s for up to 15 s while the row is not there")
        #expect(clock.now == Self.t0.addingTimeInterval(15))
        #expect(clock.sleeps.allSatisfy { $0 == 1 })
    }

    @Test func aSnapshotThatFailsMidPollKeepsPolling() async {
        let calls = FakeBrain(polls: [.failure(HaError(HaBrainText.unreachable, code: 503)), "not json",
                                      outcome("finished")])
        #expect(await run(.action("join")!, calls: calls) == .done)
    }

    @Test func anotherRequestsOutcomeIsNotThisOne() async {
        let other = "11111111-2222-4333-8444-555555555555"
        let calls = FakeBrain(polls: [outcome("failed", note: "Not you", id: other), outcome("finished")])
        #expect(await run(.action("join")!, calls: calls) == .done)
    }

    @Test func theRowIsFoundWhateverTheCaseOfItsId() async {
        let calls = FakeBrain(polls: [outcome("finished", id: Self.requestId.uppercased())])
        #expect(await run(.action("join")!, calls: calls) == .done)
    }

    // MARK: - What is sent

    @Test func targetedCommandsCarryTheTargetTheOwnerSaw() async throws {
        let calls = FakeBrain(polls: [outcome("finished")])
        _ = await run(.action("snooze")!, target: Self.offerTarget, calls: calls)
        let sent = try #require(await calls.sent.first)
        #expect(sent.word == "snooze")
        #expect(sent.minutes == 60)
        #expect(sent.target == Self.offerTarget)
        #expect(sent.requestId == Self.requestId)
    }

    @Test func acceptWithANilTargetSendsNothing() async {
        let calls = FakeBrain(polls: [outcome("finished")])
        #expect(await run(.action("accept")!, target: nil, calls: calls) == .failed(CpBrainCommandText.offerChanged))
        #expect(await calls.sent.isEmpty)
        #expect(await calls.polls == 0)
    }

    @Test(arguments: ["join", "leave"])
    func joinAndLeaveNameNoTarget(name: String) async throws {
        let calls = FakeBrain(polls: [outcome("finished")])
        _ = await run(.action(name)!, target: Self.offerTarget, calls: calls)
        #expect(try #require(await calls.sent.first).target == nil, "the brain takes a target only for offers")
    }

    // MARK: - Error copy

    @Test(arguments: [
        (HaBrainCommandReply.watchOnly, "Watch-only: the brain won’t act on your account yet"),
        (.noLocation, "Choose a location on the Hearth Brain page first"),
        (.tooMany, "Too many requests — try again in a moment"),
        (.refused("not-signed-in"), CpBrainText.brainSignedOut),
        (.refused("offer-changed"), HaBrainText.commandRefused),
        (.refused("run-active"), HaBrainText.commandRefused),
        (.refused("minutes must be 15, 30 or 60"), HaBrainText.commandRefused),
    ])
    func refusalsUseTheDashboardsWording(reply: HaBrainCommandReply, copy: String) async {
        let calls = FakeBrain(reply: .success(reply), polls: [])
        #expect(await run(.action("accept")!, calls: calls) == .failed(copy))
        #expect(await calls.polls == 0, "a refused command is never polled")
    }

    @Test(arguments: [
        (HaError(HaBrainText.unreachable, code: 503), HaBrainText.unreachable),
        (HaError(HaBrainText.notAllowed, code: 403), HaBrainText.notAllowed),
        (HaError(HaBrainText.notInstalled, code: 404), HaBrainText.unreachable),
        (HaError(HaBrainText.brainError, code: 502), HaBrainText.unreachable),
    ])
    func noBrainToAskNeverShowsACodeOrFallsBack(error: HaError, copy: String) async {
        let calls = FakeBrain(reply: .failure(error), polls: [])
        #expect(await run(.action("accept")!, calls: calls) == .failed(copy))
    }

    /// A 401 doesn't say the brain never got it, signed out or not (QA-292): its row tells, and it is never sent again.
    @Test(arguments: [HaClientText.notSent, HaClientText.unavailable, "Signed out: sign in again", "Sign-in rejected: check the token"])
    func a401IsReadBeforeAnythingIsSaid(message: String) async {
        let refused = HaError(message, code: 401), clock = FakeClock(Self.t0)
        func end(_ polls: [FakeBrain.Poll]) async -> (result: CpBrainCommandResult, reads: Int, sent: Int) {
            let brain = FakeBrain(reply: .failure(refused), polls: polls)
            let result = await CpBrainCommandRun.run(.action("join")!, target: Self.offerTarget, requestId: Self.requestId, calls: brain.calls,
                                                     clock: { clock.now }, sleep: { clock.advance($0) })
            return (result, await brain.polls, await brain.sent.count)
        }
        let done = await end([outcome("running"), outcome("finished")])
        #expect(done.result == .done && done.reads == 2 && done.sent == 1)
        let failed = await end([outcome("failed", note: nil)])
        #expect(failed.result == .failed(CpBrainCommandText.notDone) && failed.sent == 1)
        // Not found: not known, so Try again reads the row first and goes with the same id, which the brain runs once.
        let unseen = await end([])
        #expect(unseen.result == .failed(CpBrainCommandText.timeout) && unseen.sent == 1)
        #expect(cpConfirmSendEnd(result: unseen.result) == .unsettled)
        // The reading refused too: no more of them.
        let dead = await end([.failure(HaError("Signed out: sign in again", code: 401)), outcome("finished")])
        #expect(dead.result == .failed(CpBrainCommandText.timeout) && dead.reads == 1 && dead.sent == 1)
        #expect(cpConfirmSendEnd(result: dead.result) == .unsettled)
    }

    @Test func noCopyHasACodeOrATruncation() {
        let lines = [CpBrainCommandText.watchOnly, CpBrainCommandText.noLocation, CpBrainCommandText.tooMany,
                     CpBrainCommandText.offerChanged, CpBrainCommandText.timeout, CpBrainCommandText.notDone,
                     CpBrainCommandText.cardChanged]
        for line in lines {
            #expect(!line.contains("…"))
            #expect(line.range(of: #"\d{3}"#, options: .regularExpression) == nil)
        }
    }

    // MARK: - The route: brain mode never reaches the phone

    /// Review Focus 4: Accept on the Lock Screen while the app is closed. The Live Activity is
    /// drawn from Hearth Brain's answer in the App Group; its Accept key (a `LiveActivityIntent`,
    /// run in the app's process) posts `accept` with the offer the owner saw to the brain, and the
    /// phone's own ChargePoint path never runs.
    @Test func liveActivityAcceptRoutesToBrain() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let views = F.viewStore(folder)
        let body = try Self.snapshot(F.offered, target: Self.offerTarget)
        _ = await CpBrainRead.read(scope: Self.scope, store: views, since: nil, clock: { Self.t0 },
                                   snapshotJson: { body })
        guard case .follow(let record, let state) = cpLiveBrainStep(views.current(scope: Self.scope, since: nil),
                                                                   now: Self.t0) else {
            Issue.record("the Live Activity follows the brain's offer")
            return
        }
        let content = try #require(cpLiveContent(state, origin: CpBrainCard.keyOrigin(record) ?? "",
                                                 checkedAt: record.observedAt))
        #expect(content.keys.map(\.command) == ["accept", "snooze"])
        #expect(!content.origin.isEmpty, "the keys are live in brain mode")

        let brain = FakeBrain(polls: [outcome("finished")])
        let phone = Counter()
        await CpCommandRoute.perform("accept", origin: content.origin, scope: Self.scope, brainMode: true,
            brain: { request, target in
                _ = await CpBrainCommandRun.run(request, target: target, requestId: Self.requestId, calls: brain.calls,
                                                clock: Date.init, sleep: { _ in })
            },
            refuse: { _, line in Issue.record("refused: \(line)") },
            phone: { phone.add() })
        let sent = try #require(await brain.sent.first)
        #expect(sent.word == "accept")
        #expect(sent.target == Self.offerTarget, "the offer the owner saw")
        #expect(phone.count == 0, "never ChargePoint")
    }

    /// C1: an offer command must name the offer the owner saw. Without a target (an unreadable
    /// `target`, a record from before targets, an older brain) nothing is sent.
    @Test(arguments: ["accept", "snooze", "unsnooze", "rejoin", "still", "done"])
    func anOfferCommandWithNoTargetSendsNothing(name: String) async {
        let origin = CpBrainKeyOrigin(scope: Self.scope, target: nil).encoded ?? ""
        let refused = Lines()
        await CpCommandRoute.perform(name, origin: origin, scope: Self.scope, brainMode: true,
                                     brain: { _, _ in Issue.record("sent without the offer the owner saw") },
                                     refuse: { _, line in refused.add(line) }, phone: { Issue.record("phone") })
        #expect(refused.all == [CpBrainCommandText.offerChanged])
    }

    @Test(arguments: ["join", "leave"])
    func joinAndLeaveNeedNoTarget(name: String) async {
        let origin = CpBrainKeyOrigin(scope: Self.scope, target: nil).encoded ?? ""
        let words = Lines()
        await CpCommandRoute.perform(name, origin: origin, scope: Self.scope, brainMode: true,
                                     brain: { request, _ in words.add(request.word) },
                                     refuse: { _, line in Issue.record(Comment(rawValue: line)) },
                                     phone: { Issue.record("phone") })
        #expect(words.all == [name])
    }

    @Test func aLiveActivityWithNoTargetHasNoLiveKeys() {
        let record = F.record(F.offered)
        #expect(record.target == nil)
        #expect(CpBrainCard.keyOrigin(record) == nil, "no target: Accept, Snooze and Leave stay off")
        let targeted = CpBrainViewRecord(scope: Self.scope, brainNow: Self.t0, state: F.offered, display: record.display,
                                         requestedAt: Self.t0, receivedAt: Self.t0, target: Self.offerTarget)
        #expect(CpBrainCard.keyOrigin(targeted).flatMap(CpBrainKeyOrigin.decode)?.target == Self.offerTarget)
    }

    @Test func theCardsOfferKeysStayLiveWithoutATargetForTheRouteToRefuse() async throws {
        let read = await F.read(try Self.snapshot(F.offered, target: nil), store: nil)
        let card = CpBrainCard.actionable(read, scope: Self.scope, feedback: nil, now: Self.t0)
        #expect(card.brainOrigin != nil, "Join and Auto still work")
        // Android's keys stay live; `CpCommandRoute` says "The offer changed" (parity review B1).
        #expect(card.brainKeyIsLive("accept"))
        #expect(card.brainKeyIsLive("snooze"))
        #expect(card.brainKeyIsLive("join"))
        #expect(card.brainKeyIsLive("leave"))
        let withTarget = CpBrainCard.actionable(await F.read(try Self.snapshot(F.offered, target: Self.offerTarget),
                                                             store: nil), scope: Self.scope, feedback: nil, now: Self.t0)
        #expect(withTarget.brainKeyIsLive("accept"))
        #expect(F.iPhoneDisplay(F.offered).brainKeyIsLive("accept"), "outside brain mode nothing changes")
    }

    /// A confirm step's revert draws the kept answer without reading the brain again: the same card,
    /// with the same live keys, as the read that kept it.
    @Test func theKeptAnswerDrawsTheSameCardAsTheReadThatKeptIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cp-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = F.viewStore(folder)
        let read = await F.read(try Self.snapshot(F.offered, target: Self.offerTarget), store: store)
        let record = try #require(store.current(scope: Self.scope, since: nil))
        let fresh = CpBrainCard.actionable(read, scope: Self.scope, feedback: nil, now: Self.t0)
        let kept = CpBrainCard.actionable(record, feedback: nil, now: Self.t0)
        #expect(kept == fresh)
        #expect(kept.brainOrigin != nil)
        let notice = CpBrainViewRecord(scope: Self.scope, brainNow: Self.t0, state: nil, display: record.display,
                                       requestedAt: Self.t0, receivedAt: Self.t0)
        #expect(CpBrainCard.actionable(notice, feedback: nil, now: Self.t0).brainOrigin == nil, "no view: nothing to act on")
    }

    @Test func aKeyDrawnBeforeBrainModeNeverActsInBrainMode() async {
        let phoneOrigin = #"{"context":{}}"#
        let phone = Counter()
        let refused = Lines()
        await CpCommandRoute.perform("accept", origin: phoneOrigin, scope: Self.scope, brainMode: true,
                                     brain: { _, _ in Issue.record("no brain origin, nothing is sent") },
                                     refuse: { name, line in refused.add("\(name): \(line)") },
                                     phone: { phone.add() })
        #expect(phone.count == 0)
        #expect(refused.all == ["accept: \(CpBrainCommandText.cardChanged)"])
    }

    @Test func anotherAccountsKeyNeverActs() async {
        let origin = CpBrainKeyOrigin(scope: "scope-b", target: Self.offerTarget).encoded ?? ""
        let refused = Lines()
        await CpCommandRoute.perform("accept", origin: origin, scope: Self.scope, brainMode: true,
                                     brain: { _, _ in Issue.record("another account's card") },
                                     refuse: { _, line in refused.add(line) }, phone: { Issue.record("phone") })
        #expect(refused.all == [CpBrainCommandText.cardChanged])
    }

    @Test(arguments: ["open"])
    func openNeverActsInBrainMode(name: String) async {
        let origin = CpBrainKeyOrigin(scope: Self.scope, target: Self.offerTarget).encoded ?? ""
        let refused = Lines()
        await CpCommandRoute.perform(name, origin: origin, scope: Self.scope, brainMode: true,
                                     brain: { _, _ in Issue.record("no brain word") },
                                     refuse: { _, line in refused.add(line) }, phone: { Issue.record("phone") })
        #expect(refused.all == [CpBrainCommandText.cardChanged])
    }

    @Test func outsideBrainModeTheBrainIsNeverAsked() async {
        let origin = CpBrainKeyOrigin(scope: Self.scope, target: Self.offerTarget).encoded ?? ""
        let phone = Counter()
        await CpCommandRoute.perform("accept", origin: origin, scope: Self.scope, brainMode: false,
                                     brain: { _, _ in Issue.record("brain") },
                                     refuse: { _, _ in Issue.record("refused") }, phone: { phone.add() })
        await CpCommandRoute.setAuto("join", origin: origin, scope: Self.scope, brainMode: false,
                                     brain: { _ in Issue.record("brain") },
                                     refuse: { _, _ in Issue.record("refused") }, phone: { phone.add() })
        #expect(phone.count == 2, "today's path, unchanged")
    }

    @Test func theAutoPillSendsAutoOnAndAutoOffWithNoTarget() async {
        let origin = CpBrainKeyOrigin(scope: Self.scope, target: Self.offerTarget).encoded ?? ""
        let words = Lines()
        for desired in ["join", "resume", "pause"] {
            await CpCommandRoute.setAuto(desired, origin: origin, scope: Self.scope, brainMode: true,
                                         brain: { words.add($0.map(\.word).joined(separator: "+")) },
                                         refuse: { _, line in Issue.record(Comment(rawValue: line)) },
                                         phone: { Issue.record("phone") })
        }
        #expect(words.all == ["join+autoOn", "autoOn", "autoOff"])
    }

    /// QA-209: a refused Stop auto is recorded as a Stop, never as the start it is not.
    @Test func aRefusedStopOfAutoIsNamedAsOne() async {
        let refused = Lines()
        for desired in ["join", "resume", "pause"] {
            await CpCommandRoute.setAuto(desired, origin: "old card", scope: Self.scope, brainMode: true,
                                         brain: { _ in Issue.record("sent") },
                                         refuse: { name, _ in refused.add(name) },
                                         phone: { Issue.record("phone") })
        }
        #expect(refused.all == ["auto", "auto", "autoOff"])
        #expect(CpBrainCommandRequest.autoSteps("pause")?.map(\.feedbackName) == ["autoOff"], "as when it is sent")
    }

    @Test func theKeyOriginRoundTripsAndRefusesAnythingElse() throws {
        let origin = CpBrainKeyOrigin(scope: Self.scope, target: Self.offerTarget)
        let encoded = try #require(origin.encoded)
        #expect(CpBrainKeyOrigin.decode(encoded) == origin)
        #expect(CpBrainKeyOrigin.decode(String(encoded.dropFirst())) == nil)
        #expect(CpBrainKeyOrigin.decode("") == nil)
        #expect(CpBrainKeyOrigin.decode(CpBrainKeyOrigin.prefix + String(repeating: "x", count: 5_000)) == nil)
        #expect(CpBrainKeyOrigin(scope: Self.scope, target: nil).encoded.flatMap(CpBrainKeyOrigin.decode)?.target == nil)
    }

    // MARK: - The card in brain mode

    @Test func theBrainCardEnablesItsKeysWithTheOfferItShows() async throws {
        let read = await F.read(try Self.snapshot(F.offered, target: Self.offerTarget), store: nil)
        #expect(read.target == Self.offerTarget)
        let card = CpBrainCard.actionable(read, scope: Self.scope, feedback: nil, now: Self.t0)
        let origin = try #require(card.brainOrigin.flatMap(CpBrainKeyOrigin.decode))
        #expect(origin == CpBrainKeyOrigin(scope: Self.scope, target: Self.offerTarget, canStop: false))
        #expect(card.keys.map(\.command) == ["accept", "snooze"])
        #expect(card.origin == nil, "never the phone's own origin")
    }

    @Test func stopStaysAndroidsStop() async throws {
        let charging = F.state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: false),
                               charging: CpCharging(sessionId: 9, powerKw: 7.4, energyKwh: 3.25, minutes: 41, canStop: true,
                                                    miles: 12.5, seconds: 2460, vehicle: "Car", charger: "MG-29 P3"))
        let read = await F.read(try Self.snapshot(charging, target: nil), store: nil)
        #expect(read.display.keys.map(\.command) == ["stop"], "the brain's card offers Stop")
        let card = CpBrainCard.actionable(read, scope: Self.scope, feedback: nil, now: Self.t0)
        #expect(card.keys == [CpKey(command: "stop", label: "Stop")], "drawn off until the brain has stop")
        #expect(!card.brainKeyIsLive("stop"))
    }

    @Test func aNoticeIsNeverActionable() async {
        let read = await F.failing(HaError(HaBrainText.unreachable, code: 503), store: nil)
        let card = CpBrainCard.actionable(read, scope: Self.scope, feedback: nil, now: Self.t0)
        #expect(card.brainOrigin == nil)
        #expect(card == read.display)
    }

    @Test func theAutoPillsSignInOpensTheHearthBrainPage() async throws {
        let read = await F.read(try Self.snapshot(F.state(.notQueued), target: nil), store: nil)
        var signIn = read
        signIn = CpBrainReadResult(display: { var d = read.display; d.autoControl = .signin; return d }(),
                                   probe: read.probe, state: read.state, failure: read.failure, target: nil)
        let card = CpBrainCard.actionable(signIn, scope: Self.scope, feedback: nil, now: Self.t0)
        #expect(card.autoControl == .signin)
        #expect(cpAutoPillRoute(card, origin: card.brainOrigin ?? "", brainMode: true) == .brainPage, "never the phone's own sign-in")
    }

    // MARK: - Feedback on the card

    @Test func aRunningCommandShowsOnTheCardThenItsFailure() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.feedbackStore(folder)
        let display = F.iPhoneDisplay(F.offered)
        try store.begin(scope: Self.scope, command: "accept", requestId: Self.requestId, at: Self.t0)
        let pending = try #require(store.current(scope: Self.scope))
        let working = pending.applied(to: display, now: Self.t0.addingTimeInterval(2))
        #expect(working.working)
        #expect(working.statusLine == "Accepting…")

        try store.finish(requestId: Self.requestId, result: .failed(CpBrainCommandText.offerChanged),
                         at: Self.t0.addingTimeInterval(3))
        let failed = try #require(store.current(scope: Self.scope)).applied(to: display, now: Self.t0.addingTimeInterval(4))
        #expect(!failed.working)
        #expect(failed.statusLine == "Didn't accept")
        #expect(failed.railNotes == [CpBrainCommandText.offerChanged])
        #expect(failed.keys.map(\.command) == ["accept", "snooze"], "the owner can try again")

        let later = Self.t0.addingTimeInterval(CpBrainCommandFeedback.failureShownFor + 10)
        #expect(try #require(store.current(scope: Self.scope)).applied(to: display, now: later) == display)
    }

    /// I5: a command that timed out on the phone but finished on the brain is cleared by the next
    /// brain read; one the brain failed shows the brain's (safe) note.
    @Test func theNextReadSettlesATimedOutCommand() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.feedbackStore(folder)
        try store.begin(scope: Self.scope, command: "accept", requestId: Self.requestId, at: Self.t0)
        try store.finish(requestId: Self.requestId, result: .failed(CpBrainCommandText.timeout), at: Self.t0)
        try store.reconcile(with: Self.rows("running"), at: Self.t0.addingTimeInterval(30))
        #expect(store.current(scope: Self.scope)?.failure == CpBrainCommandText.timeout, "still running: kept")
        try store.reconcile(with: Self.rows("finished", id: "11111111-2222-4333-8444-555555555555"),
                            at: Self.t0.addingTimeInterval(40))
        #expect(store.current(scope: Self.scope) != nil, "another request's row")
        try store.reconcile(with: Self.rows("finished"), at: Self.t0.addingTimeInterval(60))
        #expect(store.current(scope: Self.scope) == nil, "it worked: no \"Didn't accept\"")
    }

    @Test(arguments: [("ChargePoint said no", "ChargePoint said no"), ("Got 503", CpBrainCommandText.notDone)])
    func theNextReadShowsHowTheBrainEndedIt(note: String, shown: String) throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.feedbackStore(folder)
        try store.begin(scope: Self.scope, command: "accept", requestId: Self.requestId, at: Self.t0)
        try store.finish(requestId: Self.requestId, result: .failed(CpBrainCommandText.timeout), at: Self.t0)
        try store.reconcile(with: Self.rows("failed", note: note), at: Self.t0.addingTimeInterval(60))
        let feedback = try #require(store.current(scope: Self.scope))
        #expect(feedback.failure == shown)
        #expect(feedback.endedAt == Self.t0.addingTimeInterval(60), "the timeout was overturned by the brain's row")
        try store.reconcile(with: Self.rows("failed", note: note), at: Self.t0.addingTimeInterval(120))
        #expect(store.current(scope: Self.scope)?.endedAt == Self.t0.addingTimeInterval(60), "settled once")
    }

    /// A failure the brain gave never has its time moved by later reads, so it stops showing.
    @Test func aFailedCommandsLineExpiresWhateverTheReads() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.feedbackStore(folder)
        let display = F.iPhoneDisplay(F.offered)
        try store.begin(scope: Self.scope, command: "accept", requestId: Self.requestId, at: Self.t0)
        try store.finish(requestId: Self.requestId, result: .failed("ChargePoint said no"), at: Self.t0)
        let row = Self.rows("failed", note: "ChargePoint said no")
        try store.reconcile(with: row, at: Self.t0.addingTimeInterval(60))
        try store.reconcile(with: row, at: Self.t0.addingTimeInterval(240))
        let feedback = try #require(store.current(scope: Self.scope))
        #expect(feedback.endedAt == Self.t0, "endedAt keeps its first value")
        let later = Self.t0.addingTimeInterval(CpBrainCommandFeedback.failureShownFor + 1)
        #expect(feedback.applied(to: display, now: later) == display, "the line stops showing")
    }

    @Test func aFinishedCommandLeavesNoFeedback() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.feedbackStore(folder)
        try store.begin(scope: Self.scope, command: "join", requestId: Self.requestId, at: Self.t0)
        try store.finish(requestId: "11111111-2222-4333-8444-555555555555", result: .done, at: Self.t0)
        #expect(store.current(scope: Self.scope) != nil, "another request's outcome is not this one's")
        try store.finish(requestId: Self.requestId, result: .done, at: Self.t0)
        #expect(store.current(scope: Self.scope) == nil)
    }

    @Test func aCommandLostWithItsProcessReadsAsTheTimeout() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.feedbackStore(folder)
        try store.begin(scope: Self.scope, command: "accept", requestId: Self.requestId, at: Self.t0)
        let display = F.iPhoneDisplay(F.offered)
        let card = try #require(store.current(scope: Self.scope))
            .applied(to: display, now: Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor + 1))
        #expect(!card.working)
        #expect(card.railNotes == [CpBrainCommandText.timeout])
        #expect(store.current(scope: "scope-b") == nil, "another account sees none")
    }

    // MARK: - Morning commute

    @Test func morningCommuteSendsAutoOnToTheBrainNeverSetAutoLocally() async {
        let action = CpBrainCommute.action(state: F.state(.notQueued), autojoinEnabled: true, chargeNow: true,
                                           lastArmDay: nil, today: 20_261_208, inWindow: true)
        #expect(action == .armAuto)
        let words = Lines()
        let phone = Counter()
        let armed = await CpCommuteArm.arm(brainMode: true, state: F.state(.notQueued), brain: { steps in
            words.add(steps.map(\.word).joined(separator: "+"))
            return .done
        }, phone: { phone.add() })
        #expect(armed)
        #expect(words.all == ["join+autoOn"], "Join + Auto, as the phone's setAuto(.join)")
        #expect(phone.count == 0, "never setAuto on the phone")
    }

    @Test func morningCommuteAlreadyInLineOnlyTurnsAutoOn() async {
        let words = Lines()
        let inLine = F.state(.inLine(place: 3, state: "WAITING", stations: 4, offer: nil, auto: false))
        _ = await CpCommuteArm.arm(brainMode: true, state: inLine, brain: { steps in
            words.add(steps.map(\.word).joined(separator: "+"))
            return .done
        }, phone: { Issue.record("phone") })
        #expect(words.all == ["autoOn"])
    }

    @Test func aFailedBrainArmIsNotStampedForToday() async {
        let armed = await CpCommuteArm.arm(brainMode: true, state: F.state(.notQueued),
                                           brain: { _ in .failed(CpBrainCommandText.timeout) },
                                           phone: { Issue.record("phone") })
        #expect(!armed)
    }

    @Test func outsideBrainModeMorningCommuteArmsThePhone() async {
        let phone = Counter()
        let armed = await CpCommuteArm.arm(brainMode: false, state: nil,
                                           brain: { _ in Issue.record("brain"); return .done },
                                           phone: { phone.add() })
        #expect(armed)
        #expect(phone.count == 1)
    }

    @Test func inBrainModeMorningCommuteNeverAsksForAChargePointSignIn() {
        let signedOut = F.state(.notQueued, signedOut: true)
        #expect(CpBrainCommute.action(state: signedOut, autojoinEnabled: true, chargeNow: true, lastArmDay: nil,
                                      today: 20_261_208, inWindow: true) == .none)
        #expect(CpBrainCommute.action(state: nil, autojoinEnabled: true, chargeNow: true, lastArmDay: nil,
                                      today: 20_261_208, inWindow: true) == .none, "no view: nothing known")
    }

    @Test(arguments: [
        (CpWaitlist.inLine(place: 3, state: "WAITING", stations: 4, offer: nil, auto: true), true),
        (.notQueued, true),
    ])
    func alreadyArmedOrChargingIsLeftAlone(waitlist: CpWaitlist, autoOn: Bool) {
        let state = F.state(waitlist, autoOn: autoOn)
        #expect(CpBrainCommute.action(state: state, autojoinEnabled: true, chargeNow: true, lastArmDay: nil,
                                      today: 20_261_208, inWindow: true) == .none)
    }

    /// I3: at most one attempt every 15 minutes, and one success a morning.
    @Test func theCommuteArmIsAttemptedAtMostEvery15Minutes() {
        let now = Self.t0
        #expect(CpBrainCommuteGate.due(now: now, lastAttempt: nil, lastArmDay: nil, today: 1))
        #expect(!CpBrainCommuteGate.due(now: now, lastAttempt: now.addingTimeInterval(-60), lastArmDay: nil, today: 1))
        #expect(CpBrainCommuteGate.due(now: now, lastAttempt: now.addingTimeInterval(-15 * 60), lastArmDay: nil, today: 1))
        #expect(!CpBrainCommuteGate.due(now: now, lastAttempt: nil, lastArmDay: 1, today: 1), "armed today")
        #expect(CpBrainCommuteGate.due(now: now, lastAttempt: now.addingTimeInterval(3600), lastArmDay: nil, today: 1),
                "a clock set back far asks again")
    }

    @Test func aFailedBrainReadNeverStartsTheCommute() async {
        let failed = await F.failing(HaError(HaBrainText.unreachable, code: 503), store: nil)
        let started = CpBrainCommuteRun.start(read: failed, autojoinEnabled: true, chargeNow: true, today: 1,
                                              inWindow: true, now: Self.t0, lastArmDay: nil, lastAttempt: nil,
                                              recordAttempt: { _ in Issue.record("no attempt") },
                                              recordArmed: { _ in Issue.record("not armed") },
                                              send: { _ in Issue.record("nothing sent"); return .done })
        #expect(started == nil)
    }

    /// I3: from a widget timeline the arm is started, never waited for, and never reloads anything.
    @Test func theCommuteArmNeverHoldsTheTimeline() async throws {
        let read = await F.read(try Self.snapshot(F.state(.notQueued), target: nil), store: nil)
        let attempts = Lines()
        let armed = Lines()
        let gate = Gate()
        let begun = CpBrainCommuteRun.start(
            read: read, autojoinEnabled: true, chargeNow: true, today: 7, inWindow: true, now: Self.t0,
            lastArmDay: nil, lastAttempt: nil, recordAttempt: { attempts.add("\($0.timeIntervalSince1970)") },
            recordArmed: { armed.add("\($0)") },
            send: { steps in
                await gate.wait()
                return steps.map(\.word) == ["join", "autoOn"] ? .done : .failed("wrong steps")
            })
        let task = try #require(begun)
        // `send` holds on a gate opened only below, so returning here at all is returning at once.
        #expect(attempts.all.count == 1, "the attempt is stamped before anything is sent")
        #expect(armed.all.isEmpty)
        await gate.open()
        await task.value
        #expect(armed.all == ["7"], "stamped for the day only once it worked")
    }

    @Test func aFailedCommuteArmIsNotStamped() async throws {
        let read = await F.read(try Self.snapshot(F.state(.notQueued), target: nil), store: nil)
        let armed = Lines()
        let started = CpBrainCommuteRun.start(
            read: read, autojoinEnabled: true, chargeNow: true, today: 7, inWindow: true, now: Self.t0,
            lastArmDay: nil, lastAttempt: nil, recordAttempt: { _ in }, recordArmed: { armed.add("\($0)") },
            send: { _ in .failed(CpBrainCommandText.timeout) })
        let task = try #require(started)
        await task.value
        #expect(armed.all.isEmpty)
        #expect(CpBrainCommuteRun.start(read: read, autojoinEnabled: true, chargeNow: true, today: 7, inWindow: true,
                                        now: Self.t0.addingTimeInterval(60), lastArmDay: nil, lastAttempt: Self.t0,
                                        recordAttempt: { _ in Issue.record("backed off") }, recordArmed: { _ in },
                                        send: { _ in .done }) == nil, "backs off after a failure")
    }

    @Test func brainModeWordingPointsToTheHearthBrainPage() {
        #expect(CpBrainCommuteText.checkBeforeLeave.contains("Hearth Brain page"))
        #expect(!CpBrainCommuteText.checkBeforeLeave.localizedCaseInsensitiveContains("sign in"))
        #expect(CpBrainCommuteText.workplaceTitle(nil) == "Hearth Brain’s location")
        #expect(CpBrainCommuteText.workplaceTitle(F.location) == F.location.title)
        #expect(CpBrainCommuteText.workplaceSubtitle == "Set on the Hearth Brain page")
    }

    // MARK: - Helpers

    private func run(_ request: CpBrainCommandRequest, target: HaBrainTarget? = CpBrainCommandTests.offerTarget,
                     calls: FakeBrain) async -> CpBrainCommandResult {
        await CpBrainCommandRun.run(request, target: target, requestId: Self.requestId, calls: calls.calls,
                                    clock: Date.init, sleep: { _ in })
    }

    private func running() -> FakeBrain.Poll { outcome("running") }

    private func outcome(_ word: String, note: String? = nil, id: String = Self.requestId) -> FakeBrain.Poll {
        .body(String(decoding: Self.rows(word, note: note, id: id), as: UTF8.self))
    }

    /// A snapshot body whose `requests` holds one row.
    static func rows(_ word: String, note: String? = nil, id: String = requestId) -> Data {
        var row: [String: Any] = ["id": id, "outcome": word, "source": "iphone", "command": "accept",
                                  "title": "Accept", "steps": [], "at": "2026-12-08T09:00:00-08:00"]
        row["note"] = note ?? NSNull()
        let body: [String: Any] = ["now": "2026-12-08T09:00:00-08:00", "requests": [row]]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    /// A snapshot body with the brain's phone view for `state` and its `target`.
    static func snapshot(_ state: CpState, target: HaBrainTarget?) throws -> Data {
        let data = try F.body(state)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        object["target"] = target.map(\.jsonObject) ?? NSNull()
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cp-brain-command-\(UUID().uuidString)",
                                                                      isDirectory: true)
    }

    static func feedbackStore(_ folder: URL) -> CpBrainCommandFeedbackStore {
        CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(directory: folder,
            name: CpBrainCommandFeedbackStore.recordName, maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
    }
}

/// Home Assistant's brain calls, scripted: one command reply, then one snapshot per poll.
private actor FakeBrain {
    enum Poll: ExpressibleByStringLiteral {
        case body(String), failure(HaError)
        init(stringLiteral value: String) { self = .body(value) }
    }
    struct Sent: Sendable { let word: String; let requestId: String; let minutes: Int?; let target: HaBrainTarget? }

    private let reply: Result<HaBrainCommandReply, HaError>
    private var queue: [Poll]
    private(set) var sent: [Sent] = []
    private(set) var polls = 0

    init(reply: Result<HaBrainCommandReply, HaError>? = nil, polls: [Poll]) {
        self.reply = reply ?? .success(.accepted(requestId: "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"))
        queue = polls
    }

    nonisolated var calls: CpBrainCommandCalls {
        CpBrainCommandCalls(send: { word, id, minutes, target in
            try await self.send(Sent(word: word, requestId: id, minutes: minutes, target: target))
        }, snapshotJson: { try await self.poll() })
    }

    private func send(_ item: Sent) throws -> HaBrainCommandReply {
        sent.append(item)
        return try reply.get()
    }

    private func poll() throws -> Data {
        polls += 1
        guard !queue.isEmpty else { throw HaError(HaBrainText.unreachable, code: 503) }
        switch queue.removeFirst() {
        case .body(let text): return Data(text.utf8)
        case .failure(let error): throw error
        }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    private var slept: [TimeInterval] = []
    init(_ start: Date) { value = start }
    var now: Date { lock.withLock { value } }
    var sleeps: [TimeInterval] { lock.withLock { slept } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds); slept.append(seconds) } }
}

private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
