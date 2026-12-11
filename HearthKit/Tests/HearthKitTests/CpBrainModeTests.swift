import Foundation
import XCTest
@testable import HearthCore
@testable import HearthKit

/// The brain-mode verdict (plan Task 2, rulings S1 and S3): what a probe makes of the cached
/// verdict, and the App Group record the app and the widget extension share.
final class CpBrainModeTests: XCTestCase {
    private let scope = "scope-a"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let withBrain = #"{"state":"RUNNING","components":["http","hearth_brain","sensor.hearth_brain","zone"]}"#
    private let withoutBrain = #"{"state":"RUNNING","components":["http","zone","sensor"]}"#

    private func verdict(_ mode: CpBrainMode, at date: Date? = nil, signIn: Bool = false,
                         scope: String? = nil) -> CpBrainVerdict {
        CpBrainVerdict(scope: scope ?? self.scope, mode: mode, checkedAt: date ?? t0, haSignInNeeded: signIn)
    }

    private func decide(_ probe: HaBrainProbe, components: String? = nil, cached: CpBrainVerdict?,
                        now: Date? = nil) -> CpBrainVerdict? {
        CpBrainModeRule.verdict(probe: probe, configJson: components, cached: cached, scope: scope,
                                now: now ?? t0.addingTimeInterval(60))
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-mode-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - The probe outcome becomes a verdict

    func testPresentIsBrainMode() {
        let next = decide(.present, cached: nil)
        XCTAssertEqual(next?.mode, .on)
        XCTAssertEqual(next?.checkedAt, t0.addingTimeInterval(60))
        XCTAssertEqual(next?.scope, scope)
        XCTAssertEqual(next?.runsChargePoint, true)
        XCTAssertNil(next?.note)
    }

    func testNotInstalledIsNotBrainMode() {
        let next = decide(.notInstalled, cached: nil)
        XCTAssertEqual(next?.mode, .off)
        XCTAssertEqual(next?.runsChargePoint, false)
    }

    func testNotAllowedIsBrainModeButBlocked() {
        let next = decide(.notAllowed, cached: nil)
        XCTAssertEqual(next?.mode, .notAllowed)
        XCTAssertEqual(next?.runsChargePoint, true)
        XCTAssertEqual(next?.note, "Your Home Assistant user isn’t allowed to use Hearth Brain")
    }

    func testUnreachableWithBrainComponentIsBrainModeUnreachable() {
        let next = decide(.unreachable, components: withBrain, cached: nil)
        XCTAssertEqual(next?.mode, .unreachable)
        XCTAssertEqual(next?.runsChargePoint, true)
        XCTAssertEqual(next?.note, HaBrainText.unreachable)
    }

    func testUnreachableWithoutBrainComponentIsNotBrainMode() {
        XCTAssertEqual(decide(.unreachable, components: withoutBrain, cached: verdict(.on))?.mode, .off)
    }

    /// A 503 with no readable component list (a proxy in front of a Home Assistant that is down)
    /// never pushes a phone into brain mode; a phone already in brain mode marks it unreachable.
    func testUnreachableWithUnknownComponentsNeverEntersBrainMode() {
        XCTAssertNil(decide(.unreachable, components: nil, cached: nil))
        XCTAssertNil(decide(.unreachable, components: "<html>bad gateway</html>", cached: nil))
        let off = verdict(.off)
        XCTAssertEqual(decide(.unreachable, components: nil, cached: off), off)
        XCTAssertEqual(decide(.unreachable, components: nil, cached: verdict(.on))?.mode, .unreachable)
    }

    func testNoAnswerKeepsTheCachedVerdict() {
        let cached = verdict(.on)
        XCTAssertEqual(decide(.noAnswer, cached: cached), cached)
        XCTAssertNil(decide(.noAnswer, cached: nil))
    }

    func testSignedOutKeepsTheVerdictAndAsksForHomeAssistantSignIn() {
        let next = decide(.signedOut, cached: verdict(.on))
        XCTAssertEqual(next?.mode, .on)
        XCTAssertEqual(next?.haSignInNeeded, true)
        XCTAssertNil(decide(.signedOut, cached: nil))
    }

    func testAnyAnswerClearsTheSignInPrompt() {
        let cached = verdict(.on, signIn: true)
        XCTAssertEqual(decide(.present, cached: cached)?.haSignInNeeded, false)
        XCTAssertEqual(decide(.notAllowed, cached: cached)?.haSignInNeeded, false)
    }

    /// Review Focus 5: the owner uninstalls the integration. The next probe leaves brain mode,
    /// whether Home Assistant answers 404 or (until it restarts) 503 without the component.
    func testIntegrationRemovedLeavesBrainMode() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        XCTAssertEqual(store.current(scope: scope)?.runsChargePoint, true)

        let removed = try store.apply(probe: .notInstalled, configJson: withoutBrain, scope: scope,
                                      now: t0.addingTimeInterval(10))
        XCTAssertEqual(removed?.mode, .off)
        XCTAssertEqual(store.current(scope: scope)?.runsChargePoint, false)

        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0.addingTimeInterval(20))
        let disabled = try store.apply(probe: .unreachable, configJson: withoutBrain, scope: scope,
                                       now: t0.addingTimeInterval(30))
        XCTAssertEqual(disabled?.mode, .off)
        XCTAssertEqual(store.current(scope: scope)?.mode, .off)
    }

    /// Ruling S5: Home Assistant answers 404 before custom integrations register while it
    /// restarts. Inside brain mode a 404 leaves only once `/api/config` says the integration is gone.
    func testA404InsideBrainModeLeavesOnlyWhenTheComponentsAgree() {
        let on = verdict(.on)
        XCTAssertTrue(CpBrainModeRule.needsComponents(.notInstalled, cached: on))
        XCTAssertFalse(CpBrainModeRule.needsComponents(.notInstalled, cached: verdict(.off)))
        XCTAssertFalse(CpBrainModeRule.needsComponents(.notInstalled, cached: nil))
        XCTAssertTrue(CpBrainModeRule.needsComponents(.unreachable, cached: nil))
        XCTAssertFalse(CpBrainModeRule.needsComponents(.present, cached: on))

        XCTAssertEqual(decide(.notInstalled, components: withoutBrain, cached: on)?.mode, .off)
        XCTAssertEqual(decide(.notInstalled, components: withBrain, cached: on)?.mode, .unreachable,
                       "restarting: still brain mode, the brain is not answering")
        XCTAssertEqual(decide(.notInstalled, components: nil, cached: on), on, "components unknown: unchanged")
        XCTAssertEqual(decide(.notInstalled, components: nil, cached: nil)?.mode, .off, "outside brain mode: no check")
    }

    /// The verdict keeps the time of the latest move into brain mode, which bounds the brain
    /// answers that may be shown.
    func testTheVerdictRemembersWhenBrainModeBegan() {
        let entered = decide(.present, cached: nil, now: t0)
        XCTAssertEqual(entered?.enteredAt, t0)
        let later = t0.addingTimeInterval(600)
        XCTAssertEqual(decide(.present, cached: entered, now: later)?.enteredAt, t0)
        XCTAssertEqual(decide(.unreachable, components: withBrain, cached: entered, now: later)?.enteredAt, t0)
        XCTAssertEqual(decide(.signedOut, cached: entered, now: later)?.enteredAt, t0)
        XCTAssertEqual(decide(.notAllowed, cached: entered, now: later)?.enteredAt, t0)
        let left = decide(.unreachable, components: withoutBrain, cached: entered, now: later)
        XCTAssertNil(left?.enteredAt)
        XCTAssertEqual(decide(.present, cached: left, now: later.addingTimeInterval(1))?.enteredAt,
                       later.addingTimeInterval(1), "a new stint")
    }

    func testTheStoreReportsMovesIntoAndOutOfBrainMode() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        XCTAssertTrue(try store.change(probe: .present, configJson: nil, scope: scope, now: t0).entered)
        let held = try store.change(probe: .present, configJson: nil, scope: scope, now: t0.addingTimeInterval(1))
        XCTAssertFalse(held.entered || held.left)
        XCTAssertTrue(try store.change(probe: .notInstalled, configJson: withoutBrain, scope: scope,
                                       now: t0.addingTimeInterval(2)).left)
    }

    // MARK: - Brain components

    func testBrainComponentMatchesTheIntegrationAndItsPlatforms() {
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: withBrain), true)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: #"{"state":"RUNNING","components":["hearth_brain.sensor"]}"#), true)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: withoutBrain), false)
        XCTAssertEqual(CpBrainModeRule.hasBrainComponent(configJson: #"{"state":"RUNNING","components":["hearth_brainy"]}"#), false)
        XCTAssertNil(CpBrainModeRule.hasBrainComponent(configJson: #"{"version":"2026.10"}"#))
        XCTAssertNil(CpBrainModeRule.hasBrainComponent(configJson: "not json"))
    }

    // MARK: - Scope and ordering

    func testAnotherHomeAssistantAccountNeverReadsThisVerdict() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        XCTAssertNil(store.current(scope: "scope-b"))
        XCTAssertNil(decide(.noAnswer, cached: verdict(.on, scope: "scope-b")))
    }

    func testAnOlderProbeNeverOverwritesANewerVerdict() {
        let newer = verdict(.off, at: t0.addingTimeInterval(100))
        XCTAssertEqual(decide(.present, cached: newer, now: t0.addingTimeInterval(50)), newer)
    }

    // MARK: - The App Group record

    func testTheCacheIsSharedAcrossProcessesThroughTheAppGroup() throws {
        let group = try directory()
        let app = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        let widget = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        XCTAssertNil(widget.current(scope: scope))

        let written = try app.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        XCTAssertEqual(widget.current(scope: scope), written)

        // The widget's later answer is what the app reads next.
        _ = try widget.apply(probe: .notAllowed, configJson: nil, scope: scope, now: t0.addingTimeInterval(5))
        XCTAssertEqual(app.current(scope: scope)?.mode, .notAllowed)
        XCTAssertEqual(app.current(scope: scope)?.checkedAt, t0.addingTimeInterval(5))
    }

    func testNoAnswerWritesNothing() throws {
        let group = try directory()
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        XCTAssertNil(try store.apply(probe: .noAnswer, configJson: nil, scope: scope, now: t0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: group.appendingPathComponent("cp-brain-mode.json").path))
    }

    func testConcurrentWritersAndReadersAlwaysSeeAWholeRecordAndTheNewestWins() throws {
        let group = try directory()
        let probes: [HaBrainProbe] = [.present, .notInstalled, .notAllowed]
        let scope = self.scope
        let t0 = self.t0
        let components = withoutBrain
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
            if index.isMultiple(of: 2) {
                _ = try? store.apply(probe: probes[index % probes.count], configJson: components, scope: scope,
                                     now: t0.addingTimeInterval(TimeInterval(index)))
            } else if let data = try? Data(contentsOf: group.appendingPathComponent("cp-brain-mode.json")) {
                XCTAssertNotNil(try? JSONDecoder().decode(CpBrainVerdict.self, from: data))
            }
        }
        let final = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group)).current(scope: scope)
        XCTAssertEqual(final?.checkedAt, t0.addingTimeInterval(58))
        XCTAssertEqual(final?.mode, CpBrainModeRule.verdict(probe: probes[58 % 3], configJson: nil, cached: nil,
                                                            scope: scope, now: t0)?.mode)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: group.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(leftovers, [])
    }

    func testAnUnreadableRecordReadsAsNoVerdictAndIsReplacedByTheNextAnswer() throws {
        let group = try directory()
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        try Data("{truncated".utf8).write(to: group.appendingPathComponent("cp-brain-mode.json"))
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group))
        XCTAssertNil(store.current(scope: scope))
        XCTAssertEqual(try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)?.mode, .on)
        XCTAssertEqual(store.current(scope: scope)?.mode, .on)
    }

    func testAnUnsupportedRecordVersionReadsAsNoVerdict() throws {
        let group = try directory()
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let future = #"{"version":2,"scope":"scope-a","mode":"on","checkedAt":0,"haSignInNeeded":false}"#
        try Data(future.utf8).write(to: group.appendingPathComponent("cp-brain-mode.json"))
        XCTAssertNil(CpBrainModeStore(storage: CpBrainModeFileStorage(directory: group)).current(scope: scope))
    }

    func testClearForgetsTheVerdict() throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        try store.clear()
        XCTAssertNil(store.current(scope: scope))
    }

    // MARK: - Refresh

    func testRefreshAsksForComponentsOnlyWhenTheBrainIsUnreachable() async throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        let counter = ConfigCounter()
        let config: @Sendable () async throws -> String = { [withoutBrain] in
            await counter.bump(); return withoutBrain
        }
        let present = await CpBrainModeRefresh.run(store: store, scope: scope, now: t0,
                                                   probe: { .present }, configJson: config)
        XCTAssertEqual(present?.mode, .on)
        let asked = await counter.count
        XCTAssertEqual(asked, 0)

        let unreachable = await CpBrainModeRefresh.run(store: store, scope: scope, now: t0.addingTimeInterval(1),
                                                       probe: { .unreachable }, configJson: config)
        XCTAssertEqual(unreachable?.mode, .off)
        let askedAgain = await counter.count
        XCTAssertEqual(askedAgain, 1)
    }

    func testRefreshTreatsAFailedConfigReadAsUnknownComponents() async throws {
        let store = CpBrainModeStore(storage: CpBrainModeFileStorage(directory: try directory()))
        _ = try store.apply(probe: .present, configJson: nil, scope: scope, now: t0)
        let next = await CpBrainModeRefresh.run(store: store, scope: scope, now: t0.addingTimeInterval(1),
                                                probe: { .unreachable },
                                                configJson: { throw HaError("offline") })
        XCTAssertEqual(next?.mode, .unreachable)
    }
}

private actor ConfigCounter {
    private(set) var count = 0
    func bump() { count += 1 }
}

/// The phone's control of its own Hearth Brain account (multi-account plan, Task 7): the phone
/// routes, watch-only off only after the owner confirmed (ruling M7), the account's settings as
/// the snapshot shows them, and the owner lines for a paused or unlinked account.
final class CpBrainAccountControlTests: XCTestCase {
    private static let install = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"
    private static let requestId = "00000000-0000-4000-8000-000000000001"

    /// Records every request; answers each with the next reply (the last one repeats).
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [(Int, String)]
        private(set) var requests: [URLRequest] = []
        init(_ replies: [(Int, String)]) { self.replies = replies }
        func next(_ request: URLRequest) -> (Data, URLResponse) {
            lock.lock(); defer { lock.unlock() }
            requests.append(request)
            let (code, body) = replies.count > 1 ? replies.removeFirst() : replies[0]
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        var sent: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    }

    private func client(_ recorder: Recorder) -> HaClient {
        HaClient(HaConfig(baseUrl: "https://home-\(UUID().uuidString.lowercased()).invalid/", token: "", entityId: "",
                          refreshToken: "inert"),
                 tokenProvider: { "inert-bearer" }, transport: { recorder.next($0) })
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try XCTUnwrap(request?.httpBody)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static let finished = #"{"requests":[{"id":"\#(requestId)","outcome":"finished"}]}"#

    // MARK: - Brain mode while not linked

    func testNotBoundIsStillBrainMode() async {
        let recorder = Recorder([(409, #"{"error":"not-bound"}"#)])
        let probe = await client(recorder).brainProbe(.sandbox, install: Self.install)
        XCTAssertEqual(probe, .present)
        let verdict = CpBrainModeRule.verdict(probe: probe, configJson: nil, cached: nil, scope: "scope",
                                              now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(verdict?.mode, .on, "an unlinked install never runs ChargePoint on the phone")
    }

    func testAnUnlinkedSnapshotReadIsTheSetUpCard() async {
        let recorder = Recorder([(409, #"{"error":"not-bound"}"#)])
        let client = client(recorder)
        let result = await CpBrainRead.read(scope: "scope", store: nil, since: nil,
                                            snapshotJson: { try await client.brainSnapshotJson(.sandbox, install: Self.install) })
        XCTAssertEqual(result.display.setupSentence, CpBrainText.notLinked)
        XCTAssertEqual(result.probe, .present)
    }

    /// A build that talks to the sandbox brain (Debug, the Simulator) never reaches ChargePoint
    /// itself: when its probe falls to phone mode (an integration without the sandbox), a phone
    /// sign-in or a leftover phone session must not touch a real account. Release (production)
    /// keeps today's phone path.
    func testOnlyAProductionBuildReachesChargePointFromThePhone() {
        XCTAssertTrue(CpPhoneChargePointRule.allowsLiveChargePoint(instance: .production))
        XCTAssertFalse(CpPhoneChargePointRule.allowsLiveChargePoint(instance: .sandbox))
        XCTAssertFalse(CpPhoneChargePointRule.refusal.contains("…"))
    }

    // MARK: - Commands

    func testCommandCallsUseThePhoneRoute() async throws {
        let recorder = Recorder([(202, #"{"requestId":"\#(Self.requestId)"}"#), (200, "{}")])
        let calls = CpBrainCommandCalls(client(recorder), instance: .sandbox, install: Self.install)
        _ = try await calls.send("join", Self.requestId, nil, nil)
        _ = try await calls.snapshotJson()
        let sent = recorder.sent
        XCTAssertEqual(sent.map { $0.url?.path }, ["/api/hearth_brain/sandbox/phone/command",
                                                    "/api/hearth_brain/sandbox/phone/snapshot"])
        XCTAssertTrue(sent.allSatisfy { $0.value(forHTTPHeaderField: "X-Hearth-Install") == Self.install })
        XCTAssertEqual(try body(sent.first)["deviceId"] as? String, Self.install)
    }

    func testWatchOnlyOffSendsConfirmed() async throws {
        let recorder = Recorder([(202, #"{"requestId":"\#(Self.requestId)"}"#), (200, Self.finished)])
        let request = try XCTUnwrap(CpBrainCommandRequest.watchOnlyOff(confirmed: true))
        let result = await CpBrainCommandRun.run(request, target: nil, requestId: Self.requestId,
                                                 calls: CpBrainCommandCalls(client(recorder), instance: .sandbox,
                                                                            install: Self.install),
                                                 sleep: { _ in })
        XCTAssertEqual(result, .done)
        let command = try body(recorder.sent.first)
        XCTAssertEqual(command["command"] as? String, "watchOnlyOff")
        XCTAssertEqual(command["confirmed"] as? Bool, true)
        XCTAssertEqual(command["source"] as? String, "iphone")
    }

    /// Every call names where on the phone it was sent from (`via`, brain 0.3.2): the brain's
    /// request row then reads "Received from iPhone (Widget)". Calls made without one send none.
    func testCommandCallsNameWhereOnThePhoneTheyCameFrom() async throws {
        let replies = (0..<3).map { _ in (202, #"{"requestId":"\#(Self.requestId)"}"#) }
        let recorder = Recorder(replies)
        let calls = CpBrainCommandCalls(client(recorder), instance: .sandbox, install: Self.install, via: .liveActivity)
        _ = try await calls.send("join", Self.requestId, nil, nil)
        let stop = try XCTUnwrap(HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":42}}"#.utf8)))
        _ = try await calls.sendStop?(Self.requestId, stop)
        _ = try await calls.sendConfirmed?("watchOnlyOff", Self.requestId)
        XCTAssertEqual(try recorder.sent.map { try body($0)["via"] as? String },
                       ["liveActivity", "liveActivity", "liveActivity"])

        let plain = Recorder([(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        _ = try await CpBrainCommandCalls(client(plain), instance: .sandbox, install: Self.install)
            .send("join", Self.requestId, nil, nil)
        XCTAssertNil(try body(plain.sent.first)["via"])
    }

    func testWatchOnlyOffIsNeverSentUnconfirmed() async {
        XCTAssertNil(CpBrainCommandRequest.watchOnlyOff(confirmed: false))
        XCTAssertNil(CpBrainCommandRequest.action("watchOnlyOff"), "no card or widget key can send it")
        let recorder = Recorder([(202, #"{"requestId":"\#(Self.requestId)"}"#)])
        let calls = CpBrainCommandCalls(client(recorder), instance: .sandbox, install: Self.install)
        let bare = CpBrainCommandRequest(word: "watchOnlyOff", minutes: nil, feedbackName: "watchOnlyOff")
        let result = await CpBrainCommandRun.run(bare, target: nil, calls: calls, sleep: { _ in })
        XCTAssertEqual(result, .failed(CpBrainCommandText.confirmFirst))
        XCTAssertTrue(recorder.sent.isEmpty)
        // Confirmed, but through calls that cannot send a confirmation: still nothing.
        let noConfirm = CpBrainCommandCalls(send: { _, _, _, _ in .accepted(requestId: Self.requestId) },
                                            snapshotJson: { Data() })
        let confirmed = await CpBrainCommandRun.run(CpBrainCommandRequest.watchOnlyOff(confirmed: true)!, target: nil,
                                                    calls: noConfirm, sleep: { _ in })
        XCTAssertEqual(confirmed, .failed(CpBrainCommandText.confirmFirst))
    }

    func testWatchOnlyOnAndSignInNeedNoConfirmation() throws {
        XCTAssertEqual(CpBrainCommandRequest.watchOnlyOn.word, "watchOnlyOn")
        XCTAssertFalse(CpBrainCommandRequest.watchOnlyOn.confirmed)
        XCTAssertEqual(CpBrainCommandRequest.signInNow.word, "signIn")
    }

    /// Watch-only and Sign in now are Settings' own: never drawn on the card or widget as an
    /// operation ("Working…", "Didn't …"), and never in place of a card command's feedback.
    func testSettingsOnlyCommandsNeverShowOnTheCard() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cp-feedback-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: folder, name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.begin(scope: "scope", command: "accept", requestId: Self.requestId, at: now)
        let words = [CpBrainCommandRequest.watchOnlyOn, CpBrainCommandRequest.signInNow,
                     try XCTUnwrap(CpBrainCommandRequest.watchOnlyOff(confirmed: true))].map(\.feedbackName)
        XCTAssertEqual(Set(words), CpBrainCommandRequest.settingsOnlyWords)
        for word in words {
            try store.begin(scope: "scope", command: word, requestId: UUID().uuidString.lowercased(), at: now)
            XCTAssertEqual(store.current(scope: "scope")?.command, "accept", "\(word) leaves the card's command")
            // Running, failed, and timed out: none is drawn.
            let cases: [(endedAt: Date?, failure: String?, after: TimeInterval)] = [
                (nil, nil, 1), (now, "Didn't", 1), (nil, nil, CpBrainCommandFeedback.pendingFor + 1),
            ]
            for item in cases {
                let feedback = CpBrainCommandFeedback(scope: "scope", command: word, requestId: Self.requestId,
                                                      startedAt: now, endedAt: item.endedAt, failure: item.failure,
                                                      done: false)
                XCTAssertEqual(feedback.applied(to: .sample, now: now.addingTimeInterval(item.after)), .sample, word)
            }
        }
    }

    func testPausedAndNotBoundAreOwnerLines() async {
        XCTAssertEqual(CpBrainCommandText.line(for: .refused("paused")), HaBrainText.paused)
        XCTAssertEqual(CpBrainCommandText.line(for: .refused("not-bound")), HaBrainText.notBound)
        // A paused brain's 423 ends the command at once, with its line.
        let recorder = Recorder([(423, #"{"error":"paused"}"#)])
        let result = await CpBrainCommandRun.run(CpBrainCommandRequest.signInNow, target: nil,
                                                 calls: CpBrainCommandCalls(client(recorder), instance: .sandbox,
                                                                            install: Self.install),
                                                 sleep: { _ in })
        XCTAssertEqual(result, .failed(HaBrainText.paused))
        XCTAssertEqual(recorder.sent.count, 1)
    }

    func testNoInstallIdEndsAtOnce() async {
        let recorder = Recorder([(200, "{}")])
        let result = await CpBrainCommandRun.run(CpBrainCommandRequest.signInNow, target: nil,
                                                 calls: CpBrainCommandCalls(client(recorder), instance: .sandbox,
                                                                            install: nil),
                                                 sleep: { _ in })
        XCTAssertEqual(result, .failed(HaBrainText.noInstall))
        XCTAssertTrue(recorder.sent.isEmpty, "the sandbox is never asked without an install id")
    }

    // MARK: - The account as the snapshot shows it

    private static let snapshot = #"""
    {"health":"signedIn","watchOnly":true,"acceptMode":"lastTwoMinutes",
     "run":{"active":true,"auto":true,"startedAt":null,"source":"iphone","state":"WAITING","deadline":null},
     "account":{"hint":"r•••@g•••.com"},"alert":null,
     "settings":{"acceptMode":"lastTwoMinutes","alerts":{"offer":true,"accepted":false,"snoozed":true,"second":false,"move":true},
                 "location":{"id":"loc-00000000fa4e0001","name":"Main garage"},"watchOnly":true,"historyDays":30}}
    """#

    func testAccountSettingsFromTheSnapshot() throws {
        let account = try XCTUnwrap(CpBrainSnapshotRead(json: Data(Self.snapshot.utf8)).account)
        XCTAssertTrue(account.watchOnly)
        XCTAssertEqual(account.acceptMode, .lastTwoMinutes)
        XCTAssertEqual(account.alerts, ["offer": true, "accepted": false, "snoozed": true, "second": false, "move": true])
        XCTAssertEqual(account.place, CpBrainAccountSettings.Place(id: "loc-00000000fa4e0001", name: "Main garage"))
        XCTAssertTrue(account.autoOn)
        XCTAssertTrue(account.inLine)
        XCTAssertEqual(account.signInHint, "r•••@g•••.com")
    }

    func testAnOlderOrOddSnapshotHasNoAccountSettings() {
        XCTAssertNil(CpBrainSnapshotRead(json: Data(#"{"health":"signedIn"}"#.utf8)).account)
        XCTAssertNil(CpBrainSnapshotRead(json: Data(#"{"settings":{"watchOnly":"yes","acceptMode":"rightAway"}}"#.utf8)).account)
        XCTAssertNil(CpBrainSnapshotRead(json: Data(#"{"settings":{"watchOnly":false,"acceptMode":"someday"}}"#.utf8)).account)
    }

    /// The brain's own account object (`brain/Tests/Fixtures/wire-0.3/snapshot-account.json`,
    /// `{hint, paused, idle}`), read from the brain's fixture file itself, so a change there fails here.
    static func laneCAccount() throws -> String {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("brain/Tests/Fixtures/wire-0.3/snapshot-account.json")
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    func testThePausedAndIdleFlagsAreReadWhenPresent() throws {
        func account(_ object: String) throws -> CpBrainAccountSettings {
            let json = #"{"settings":{"watchOnly":true,"acceptMode":"rightAway"},"account":"# + object + "}"
            return try XCTUnwrap(CpBrainSnapshotRead(json: Data(json.utf8)).account)
        }
        let fixture = try account(try Self.laneCAccount())
        XCTAssertEqual(fixture.paused, true)
        XCTAssertEqual(fixture.idle, true)
        XCTAssertNil(fixture.signInHint)
        let active = try account(#"{"hint":"r•••@g•••.com","paused":false,"idle":false}"#)
        XCTAssertEqual(active.paused, false)
        XCTAssertEqual(active.idle, false)
        let today = try account(#"{"hint":null}"#)
        XCTAssertNil(today.paused, "today's snapshot says nothing")
        XCTAssertNil(today.idle)
        XCTAssertNil(try account(#"{"hint":null,"paused":1,"idle":"true"}"#).paused, "only a JSON boolean")
        XCTAssertNil(try account(#"{"hint":null,"paused":1,"idle":"true"}"#).idle)
        let topLevel = #"{"settings":{"watchOnly":true,"acceptMode":"rightAway"},"paused":true}"#
        XCTAssertNil(try XCTUnwrap(CpBrainSnapshotRead(json: Data(topLevel.utf8)).account).paused,
                     "only the account object's flag")
    }

    func testAMissingPartReadsAsOff() throws {
        let json = #"{"settings":{"watchOnly":false,"acceptMode":"rightAway","location":null}}"#
        let account = try XCTUnwrap(CpBrainSnapshotRead(json: Data(json.utf8)).account)
        XCTAssertNil(account.place)
        XCTAssertFalse(account.autoOn)
        XCTAssertFalse(account.inLine)
        XCTAssertFalse(account.alert("offer"))
        XCTAssertNil(account.signInHint)
    }

    func testAutoSwitchSteps() throws {
        let inLine = try XCTUnwrap(CpBrainSnapshotRead(json: Data(Self.snapshot.utf8)).account)
        XCTAssertEqual(inLine.autoSteps(on: true).map(\.word), ["autoOn"])
        XCTAssertEqual(inLine.autoSteps(on: false).map(\.word), ["autoOff"])
        let idle = try XCTUnwrap(CpBrainSnapshotRead(json: Data(#"{"settings":{"watchOnly":false,"acceptMode":"rightAway"}}"#.utf8)).account)
        XCTAssertEqual(idle.autoSteps(on: true), [], "Settings never joins: Join & auto-run is the card's, behind its confirm")
        XCTAssertEqual(idle.autoSteps(on: false).map(\.word), ["autoOff"])
    }

    /// The incident of TestFlight 70: right under Watch-only, the Auto-waitlist switch joined a
    /// real queue (join, then autoOn) with no confirm. Not in line, the row is words only.
    func testTheAutoRowIsWordsOnlyUntilYouJoin() throws {
        let inLine = try XCTUnwrap(CpBrainSnapshotRead(json: Data(Self.snapshot.utf8)).account)
        XCTAssertEqual(inLine.autoRow, .toggle(on: inLine.autoOn))
        let idle = try XCTUnwrap(CpBrainSnapshotRead(json: Data(#"{"settings":{"watchOnly":false,"acceptMode":"rightAway"}}"#.utf8)).account)
        XCTAssertEqual(idle.autoRow, .joinFirst)
        XCTAssertFalse(CpSettingsAutoText.joinFirst.contains("…"))
        XCTAssertNil(CpSettingsAutoText.joinFirst.rangeOfCharacter(from: .decimalDigits))
    }

    /// Settings' Auto switch, on both pages (the phone's own and the brain account's): on arms
    /// Auto only for a place in line, off disarms it, and it never asks for `.join`.
    func testTheSettingsSwitchNeverJoins() {
        XCTAssertEqual(CpSettingsAutoRow(autoOn: false, inLine: false), .joinFirst)
        XCTAssertEqual(CpSettingsAutoRow(autoOn: false, inLine: true), .toggle(on: false))
        XCTAssertEqual(CpSettingsAutoRow(autoOn: true, inLine: true), .toggle(on: true))
        XCTAssertEqual(CpSettingsAutoRow(autoOn: true, inLine: false), .toggle(on: true), "on can always be turned off")
        XCTAssertEqual(CpSettingsAutoRow.desired(on: true, inLine: true), .resume)
        XCTAssertNil(CpSettingsAutoRow.desired(on: true, inLine: false))
        XCTAssertEqual(CpSettingsAutoRow.desired(on: false, inLine: false), .pause)
        XCTAssertEqual(CpSettingsAutoRow.desired(on: false, inLine: true), .pause)
        for desired in [CpDesiredAutoAction.resume, .pause] { XCTAssertTrue(CpSettingsAutoRow.allows(desired)) }
        XCTAssertFalse(CpSettingsAutoRow.allows(.join), "a Settings edit can never join")
        for inLine in [false, true] {
            for on in [false, true] {
                XCTAssertNotEqual(CpSettingsAutoRow.desired(on: on, inLine: inLine), .join)
            }
        }
    }

    func testSignInRowSubtitle() {
        typealias T = CpBrainAccountText
        XCTAssertEqual(T.signInSubtitle(.health(.signedIn), hint: "r•••@g•••.com"), "Signed in as r•••@g•••.com")
        XCTAssertEqual(T.signInSubtitle(.health(.signedIn), hint: nil), T.signedIn)
        XCTAssertEqual(T.signInSubtitle(.health(.noCredentials), hint: nil), T.notSetUp)
        XCTAssertEqual(T.signInSubtitle(.health(.rejected), hint: "r•••@g•••.com"), T.rejected)
        XCTAssertEqual(T.signInSubtitle(.unread, hint: nil), T.unknown)
        for line in [T.signedIn, T.notSetUp, T.rejected, T.unknown, T.watchOnlyOffMessage] {
            XCTAssertFalse(line.contains("…"), "no ellipsis")
            XCTAssertNil(line.rangeOfCharacter(from: .decimalDigits), "no code or id")
        }
        XCTAssertTrue(T.signInWarn(.health(.rejected)))
        XCTAssertFalse(T.signInWarn(.health(.signedIn)))
    }
}
