import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The phone's push registration (Phase 3b, I2–I4): the install id, the tokens' format and
/// environment, and when a registration goes to Hearth Brain (on a change, debounced, never twice
/// for the same body, and an empty one on leaving brain mode). No ActivityKit, no network.
@Suite struct CpPushRegistrarTests {
    private static let installId = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// Inert stand-ins in the tokens' shape: never a real device's.
    private static let alert = String(repeating: "ab", count: 32)
    private static let alert2 = String(repeating: "ac", count: 32)
    private static let start = String(repeating: "cd", count: 40)
    private static let activity = String(repeating: "ef", count: 40)

    private static func context(brainMode: Bool, scope: String = "scope-home",
                                awaitsPushToStart: Bool = false) -> CpPushContext {
        CpPushContext(brainMode: brainMode, deviceId: installId, environment: .sandbox, scope: scope,
                      awaitsPushToStart: awaitsPushToStart)
    }

    // MARK: - Format

    @Test func tokensAreLowercaseHex() {
        #expect(cpPushTokenHex(Data([0xAB, 0x01, 0xFF, 0x00])) == "ab01ff00")
        #expect(cpPushTokenHex(Data()) == "")
    }

    // MARK: - Install id (I2)

    @Test func installIdIsARandomLowercaseUuidKeptAcrossReads() throws {
        let storage = MemoryStorage()
        let first = try CpPushInstallId.resolve(storage)
        #expect(UUID(uuidString: first) != nil)
        #expect(first == first.lowercased())
        #expect(try CpPushInstallId.resolve(storage) == first, "kept, never made again")
    }

    @Test(arguments: ["", "not-a-uuid", "5F0C3D1E-8A2B-4C6D-9E7F-102938475600"])
    func aDamagedInstallIdIsReplaced(stored: String) throws {
        let storage = MemoryStorage(Data(stored.utf8))
        let id = try CpPushInstallId.resolve(storage, make: { UUID(uuidString: Self.installId)! })
        #expect(id == Self.installId)
        #expect(try storage.read() == Data(Self.installId.utf8))
    }

    /// Every brain command the app sends goes through `CpBrainCommandCalls`: each names this install.
    @Test func commandCallsCarryTheInstallId() async throws {
        let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
        let seen = Box<Data?>(nil)
        let client = HaClient(HaConfig(baseUrl: "https://home.invalid/", token: "", entityId: "", refreshToken: "inert"),
                              tokenProvider: { "inert-bearer" }, transport: { request in
            seen.set(request.httpBody)
            let response = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"requestId":"\#(requestId)"}"#.utf8), response)
        })
        let calls = CpBrainCommandCalls(client, instance: .production, install: Self.installId)
        _ = try await calls.send("join", requestId, nil, nil)
        let object = try JSONSerialization.jsonObject(with: try #require(seen.value)) as? [String: Any]
        #expect(object?["deviceId"] as? String == Self.installId)
    }

    /// Stop goes through its own call (#100's `sendStop`): it names this install too.
    @Test func theStopBodyCarriesTheInstallId() async throws {
        let requestId = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
        let seen = Box<Data?>(nil)
        let client = HaClient(HaConfig(baseUrl: "https://home.invalid/", token: "", entityId: "", refreshToken: "inert"),
                              tokenProvider: { "inert-bearer" }, transport: { request in
            seen.set(request.httpBody)
            let response = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"requestId":"\#(requestId)"}"#.utf8), response)
        })
        let stop = try #require(HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":42}}"#.utf8)))
        let sendStop = try #require(CpBrainCommandCalls(client, instance: .production, install: Self.installId).sendStop)
        _ = try await sendStop(requestId, stop)
        let object = try JSONSerialization.jsonObject(with: try #require(seen.value)) as? [String: Any]
        #expect(object?["command"] as? String == "stop")
        #expect((object?["target"] as? [String: Any])?["sessionId"] as? Int == 42)
        #expect(object?["deviceId"] as? String == Self.installId)
    }

    // MARK: - Environment

    @Test func environmentComesFromHowTheBuildIsSigned() {
        let profile = { (value: String) in
            Data("garbage\u{0}<plist><dict><key>Entitlements</key><dict><key>aps-environment</key>\n\t<string>\(value)</string></dict></dict></plist>".utf8)
        }
        #expect(CpPushEnvironmentRule.environment(embeddedProfile: nil, simulator: false) == .production,
                "TestFlight and the App Store embed no profile")
        #expect(CpPushEnvironmentRule.environment(embeddedProfile: profile("development"), simulator: false) == .sandbox)
        #expect(CpPushEnvironmentRule.environment(embeddedProfile: profile("production"), simulator: false) == .production)
        #expect(CpPushEnvironmentRule.environment(embeddedProfile: Data("no key".utf8), simulator: false) == .sandbox)
        #expect(CpPushEnvironmentRule.environment(embeddedProfile: nil, simulator: true) == .sandbox)
    }

    // MARK: - The push-to-start token (QA-02)

    /// QA-02: the owner's iPhone registered without its push-to-start token on every launch since
    /// 2026-12-15, because the app only took it from `pushToStartTokenUpdates`, which need not yield
    /// on a launch. ActivityKit's own copy (`Activity.pushToStartToken`) is read at every send.
    @Test func thePushToStartTokenActivityKitKeepsIsRegisteredWhenTheStreamNeverYields() async throws {
        let harness = Harness(Self.context(brainMode: true), systemPushToStart: Self.start)
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        let sent = await harness.log.sent
        #expect(sent.count == 1)
        #expect(sent.last?.pushToStartToken == Self.start)
        #expect(sent.last?.alertToken == Self.alert)
    }

    /// A launch's first registration waits a little for the push-to-start token, so the brain,
    /// which replaces the phone's whole record, is never sent a body without it while it is coming.
    @Test func theFirstRegistrationOfALaunchWaitsForThePushToStartToken() async throws {
        let harness = Harness(Self.context(brainMode: true, awaitsPushToStart: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.pass()                        // the debounce; the wait begins
        await harness.pass(release: false)
        await harness.registrar.setPushToStartToken(Self.start)
        await harness.settle(sleeps: 2)             // the wait and the new change's debounce
        let sent = await harness.log.sent
        #expect(sent.count == 1, "one registration, never one without the token first")
        #expect(sent.first?.pushToStartToken == Self.start)
        #expect(harness.sleeps.contains(CpPushRegistrar.pushToStartWait))
    }

    /// No token comes (Live Activities off, an older iOS): after the wait the rest is registered,
    /// and later changes in the same launch do not wait again.
    @Test func withoutAPushToStartTokenTheWaitEndsOnceAndTheRestIsRegistered() async throws {
        let harness = Harness(Self.context(brainMode: true, awaitsPushToStart: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.pass()                        // the debounce
        await harness.settle()                      // the wait
        #expect(await harness.log.sent.map(\.pushToStartToken) == [nil])
        await harness.registrar.setAlertToken(Self.alert2)
        await harness.settle()
        #expect(await harness.log.sent.count == 2)
        #expect(harness.sleeps.filter { $0 == CpPushRegistrar.pushToStartWait }.count == 1, "waited once")
    }

    /// The token changed while the app was away (no stream yield in this launch): the foreground's
    /// nudge reads ActivityKit's new one and registers it.
    @Test func aChangedPushToStartTokenIsRegisteredAtTheNextNudge() async throws {
        let system = Box<String?>(Self.start)
        let harness = Harness(Self.context(brainMode: true), systemPushToStart: { system.value })
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        let renewed = String(repeating: "ce", count: 40)
        system.set(renewed)
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.map(\.pushToStartToken) == [Self.start, renewed])
    }

    // MARK: - QA-47: the push-to-start token in every registration

    /// QA-47: every registration carries ActivityKit's current token when it has one, which wins
    /// over a stale one held from the stream; a moment with none never drops the held one.
    @Test func everyRegistrationCarriesTheCurrentPushToStartToken() async throws {
        let system = Box<String?>(nil)
        let harness = Harness(Self.context(brainMode: true), systemPushToStart: { system.value })
        await harness.registrar.setPushToStartToken(Self.start)    // the stream's, at launch
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        let rotated = String(repeating: "c1", count: 40)
        system.set(rotated)                                         // ActivityKit's current one now differs
        await harness.registrar.setAlertToken(Self.alert2)
        await harness.settle()
        system.set(nil)                                             // a moment iOS reports none
        await harness.registrar.setActivityToken(Self.activity, for: "activity-1")
        await harness.settle()
        #expect(await harness.log.sent.map(\.pushToStartToken) == [Self.start, rotated, rotated])
    }

    /// QA-47: a rotation the stream brings re-registers at once: no nudge, no 24 h wait.
    @Test func aRotatedPushToStartTokenReRegistersImmediately() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setPushToStartToken(Self.start)
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        let rotated = String(repeating: "c2", count: 40)
        await harness.registrar.setPushToStartToken(rotated)
        await harness.settle()
        let sent = await harness.log.sent
        #expect(sent.map(\.pushToStartToken) == [Self.start, rotated])
        #expect(sent.last?.alertToken == Self.alert)
    }

    /// QA-47: when iOS has no push-to-start token after the wait, the phone's diagnostics say so
    /// (no token values), once per launch.
    @Test func aMissingPushToStartTokenRecordsTheDiagnostic() async throws {
        let harness = Harness(Self.context(brainMode: true, awaitsPushToStart: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.pass()
        await harness.settle()
        #expect(harness.missing.value == 1)
        await harness.registrar.setAlertToken(Self.alert2)
        await harness.settle()
        #expect(harness.missing.value == 1, "once per launch")
        // With a token present, nothing is recorded.
        let present = Harness(Self.context(brainMode: true, awaitsPushToStart: true), systemPushToStart: Self.start)
        await present.registrar.setAlertToken(Self.alert)
        await present.settle()
        #expect(present.missing.value == 0)
    }

    /// QA-53: the owner's iPhone sent nothing for days: no token, the same token-less body every
    /// launch, so the 24 h dedup held each one back and nothing said why. A launch with no
    /// push-to-start token says so at once, then registers once past the dedup.
    @Test func aMissingPushToStartTokenSendsOneRegistrationPastTheDedup() async throws {
        let first = Harness(Self.context(brainMode: true, awaitsPushToStart: true))
        await first.registrar.setAlertToken(Self.alert)
        await first.pass()
        await first.settle()
        let kept = try #require(first.record.value)
        let relaunched = Harness(Self.context(brainMode: true, awaitsPushToStart: true), record: kept,
                                 now: Self.now.addingTimeInterval(3600))
        await relaunched.registrar.setAlertToken(Self.alert)
        await relaunched.pass()
        await relaunched.settle()
        #expect(await relaunched.log.sent.count == 1, "one registration past the dedup")
        #expect(relaunched.reasons.value == [.afterWait])
        let events = relaunched.events.value
        let noted = try #require(events.firstIndex(of: "missing afterWait"))
        let sent = try #require(events.firstIndex(of: "send"))
        #expect(noted < sent, "the note is recorded before the send")
        // At most once per launch.
        await relaunched.registrar.nudge()
        await relaunched.settle()
        #expect(await relaunched.log.sent.count == 1)
        #expect(relaunched.missing.value == 1)
    }

    /// QA-53: Live Activities off (no wait: no token can come) still says the token is missing,
    /// at once and why, and still registers once past the dedup.
    @Test func withLiveActivitiesOffTheMissingNoteComesAtOnce() async throws {
        let first = Harness(Self.context(brainMode: true))
        await first.registrar.setAlertToken(Self.alert)
        await first.settle()
        let kept = try #require(first.record.value)
        let relaunched = Harness(Self.context(brainMode: true), record: kept, now: Self.now.addingTimeInterval(3600))
        await relaunched.registrar.setAlertToken(Self.alert)
        await relaunched.settle()
        #expect(relaunched.reasons.value == [.activitiesOff])
        #expect(!relaunched.sleeps.contains(CpPushRegistrar.pushToStartWait), "no wait")
        #expect(await relaunched.log.sent.count == 1)
    }

    /// QA-53: with the token present, the dedup still holds (nothing missing, nothing forced).
    @Test func aPresentPushToStartTokenKeepsTheDedup() async throws {
        let first = Harness(Self.context(brainMode: true, awaitsPushToStart: true), systemPushToStart: Self.start)
        await first.registrar.setAlertToken(Self.alert)
        await first.settle()
        let kept = try #require(first.record.value)
        let relaunched = Harness(Self.context(brainMode: true, awaitsPushToStart: true), record: kept,
                                 now: Self.now.addingTimeInterval(3600), systemPushToStart: Self.start)
        await relaunched.registrar.setAlertToken(Self.alert)
        await relaunched.settle()
        #expect(await relaunched.log.sent.isEmpty)
        #expect(relaunched.missing.value == 0)
    }

    /// QA-53 (a): the launch and foreground diagnostic of Live Activity authorization: switches
    /// and whether a push-to-start token is held, never a token.
    @Test(arguments: [(true, true, true), (false, false, false), (true, false, false), (false, true, true)])
    func theAuthorizationNoteSaysEachSwitch(_ enabled: Bool, _ frequent: Bool, _ present: Bool) {
        let note = CpLiveAuthorizationNote(activitiesEnabled: enabled, frequentPushesEnabled: frequent,
                                           pushToStartPresent: present)
        #expect(note.name == "authorization")
        #expect(note.state == (enabled ? "on" : "off"))
        #expect(note.reason == (frequent ? "frequentOn" : "frequentOff"))
        #expect(note.hasToken == present)
        for word in [note.name, note.state, note.reason] {
            #expect(word.count <= CpPhoneDiagnosticPolicy.maxWordLength)
        }
    }

    /// QA-53 review item 4: with no context (outside brain mode, nothing ever registered: the
    /// registration iOS now gives at every launch) nothing is scheduled, so no background time is
    /// held for a send that can't happen. A later change with a context still sends what is held.
    @Test func withNoContextATokenChangeSchedulesNothing() async throws {
        let harness = Harness(Self.context(brainMode: true))
        harness.context.set(nil)
        await harness.registrar.setAlertToken(Self.alert)
        await harness.registrar.idle()
        #expect(harness.events.value.isEmpty, "no hold, no debounce, no send")
        harness.context.set(Self.context(brainMode: true))
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.map(\.alertToken) == [Self.alert])
    }

    /// QA-03 review: a background wake is suspended within seconds, so the app's background time
    /// is held from the change itself, across the debounce and the push-to-start wait, until the
    /// send is done; never only around the send.
    @Test func backgroundTimeIsHeldFromTheChangeUntilTheSendIsDone() async throws {
        let harness = Harness(Self.context(brainMode: true, awaitsPushToStart: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.pass()                        // the debounce
        await harness.settle()                      // the push-to-start wait
        let events = harness.events.value
        #expect(events.first == "hold", "held before the debounce began")
        #expect(events.firstIndex(of: "sleep 2.0") ?? -1 > events.firstIndex(of: "hold") ?? Int.max)
        #expect(events.firstIndex(of: "sleep 5.0") ?? Int.max < events.firstIndex(of: "send") ?? -1)
        #expect(events.last == "release", "released only after the send")
        #expect(events.filter { $0 == "hold" }.count == events.filter { $0 == "release" }.count)
    }

    // MARK: - When to send (I4)

    @Test func registrationSentOnTokenChange() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        let sent = await harness.log.sent
        #expect(sent == [CpPushRegistration(deviceId: Self.installId, environment: .sandbox, scope: "scope-home",
                                            alertToken: Self.alert, pushToStartToken: nil, activityTokens: [])])
        await harness.registrar.setAlertToken(Self.alert2)
        await harness.settle()
        #expect(await harness.log.sent.last?.alertToken == Self.alert2)
        #expect(await harness.registrar.lastOutcome == .registered)
        #expect(harness.record.value != nil, "the brain holds this phone now")
    }

    /// 0.3.2: the widget's WidgetKit push token goes to a brain that takes one, never to an older
    /// brain (it refuses the key); a brain that starts taking it hears it at once.
    @Test func theWidgetTokenGoesOnlyToABrainThatTakesIt() async throws {
        let widget = String(repeating: "9a", count: 64)
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.registrar.setWidgetToken(widget)
        await harness.settle()
        #expect(await harness.log.sent.last?.widgetToken == nil, "a 0.3.1 brain refuses the key")

        harness.context.set(CpPushContext(brainMode: true, deviceId: Self.installId, environment: .sandbox,
                                          scope: "scope-home", takesWidgetToken: true))
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 2)
        #expect(await harness.log.sent.last?.widgetToken == widget)
        #expect(await harness.log.sent.last?.alertToken == Self.alert)
    }

    /// A brain that says it takes the widget token but answers 400: the same registration goes
    /// once more without it, and the token stays out until the link or the token changes.
    @Test func aRefusedWidgetTokenIsRetriedOnceWithout() async throws {
        let widget = String(repeating: "9a", count: 64)
        let harness = Harness(CpPushContext(brainMode: true, deviceId: Self.installId, environment: .sandbox,
                                            scope: "scope-home", takesWidgetToken: true),
                              outcome: .failed(HaBrainText.pushRefused))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.registrar.setWidgetToken(widget)
        await harness.log.refuseWidgetTokens()
        await harness.settle()
        let sent = await harness.log.sent
        #expect(sent.map { $0.widgetToken != nil } == [true, false])
        #expect(sent.last?.alertToken == Self.alert)
        #expect(await harness.registrar.lastOutcome == .registered)
        #expect(harness.record.value != nil)
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 2, "not sent again with the refused token")
    }

    /// Unlinked: what the old account took is forgotten, nothing is sent, and the next link
    /// registers in full.
    @Test func unlinkingForgetsTheOldDestination() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        #expect(harness.record.value != nil)
        await harness.registrar.unlinked()
        #expect(harness.record.value == nil)
        #expect(await harness.log.sent.count == 1, "nothing sent on unlinking")
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 2, "the same body goes again: no account holds it")
    }

    @Test func noResendWhenUnchanged() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        await harness.registrar.setAlertToken(Self.alert)
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 1, "the same body after a 204 is not sent again")
    }

    @Test func changesWithinTheDebounceAreOneRegistration() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.registrar.setPushToStartToken(Self.start)
        await harness.registrar.setActivityToken(Self.activity, for: "activity-1")
        await harness.settle(sleeps: 3)
        let sent = await harness.log.sent
        #expect(sent.count == 1)
        #expect(sent.first?.pushToStartToken == Self.start)
        #expect(sent.first?.activityTokens == [Self.activity])
        #expect(harness.sleeps.allSatisfy { $0 == CpPushRegistrar.debounce })
    }

    @Test func anEndedActivityLeavesTheRegistration() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setActivityToken(Self.activity, for: "activity-1")
        await harness.settle()
        await harness.registrar.setActivityToken(nil, for: "activity-1")
        await harness.settle()
        #expect(await harness.log.sent.map(\.activityTokens) == [[Self.activity], []])
    }

    /// Brain 0.3.2 takes when the phone started its activity, so its first push is later than the
    /// start ActivityKit stamped with the phone's clock (review of #146). An older brain refuses an
    /// unknown key: the start is left out of the body.
    @Test func theActivitysStartGoesOnlyToABrainThatTakesIt() async throws {
        let started = Self.now.addingTimeInterval(-3.4)
        let newer = CpPushContext(brainMode: true, deviceId: Self.installId, environment: .sandbox, scope: "scope-home",
                                  sendsActivityStart: true)
        let harness = Harness(newer)
        await harness.registrar.setActivityToken(Self.activity, for: "activity-1", startedAt: started)
        await harness.settle()
        let sent = try #require(await harness.log.sent.last)
        #expect(sent.activityStartedAt == started)
        let body = try #require(try JSONSerialization.jsonObject(with: sent.body()) as? [String: Any])
        #expect(body["activityStartedAt"] as? Double == started.timeIntervalSince1970)
        // A token update for the same activity keeps its start.
        await harness.registrar.setActivityToken(Self.alert, for: "activity-1")
        await harness.settle()
        #expect(await harness.log.sent.last?.activityStartedAt == started)

        let older = Harness(Self.context(brainMode: true))
        await older.registrar.setActivityToken(Self.activity, for: "activity-1", startedAt: started)
        await older.settle()
        let plain = try #require(await older.log.sent.last)
        #expect(plain.activityStartedAt == nil)
        let plainBody = try #require(try JSONSerialization.jsonObject(with: plain.body()) as? [String: Any])
        #expect(plainBody["activityStartedAt"] == nil, "0.3.1 refuses an unknown key")
    }

    @Test func noActivityNoStart() {
        let registration = CpPushRegistration(deviceId: Self.installId, environment: .sandbox, scope: "s",
                                              alertToken: Self.alert, pushToStartToken: nil, activityTokens: [],
                                              activityStartedAt: Self.now)
        #expect(registration.activityStartedAt == nil)
    }

    @Test func leavingBrainModeForgetsDevice() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        harness.context.set(Self.context(brainMode: false))
        await harness.registrar.nudge()
        await harness.settle()
        let last = try #require(await harness.log.sent.last)
        #expect(last.forgetsDevice)
        #expect(last.deviceId == Self.installId)
        #expect(harness.record.value == nil)
        // Forgotten once: later nudges outside brain mode send nothing.
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 2)
    }

    /// The brain may still hold the phone from an earlier launch: the forget goes out after a
    /// relaunch outside brain mode too.
    @Test func aPhoneTheBrainKnowsIsForgottenAfterARelaunch() async throws {
        let harness = Harness(Self.context(brainMode: false),
                              record: CpPushSentRecord(digest: "earlier", at: Self.now))
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.map(\.forgetsDevice) == [true])
    }

    /// A relaunch with the same tokens sends nothing: the brain took this body already.
    @Test func noResendAfterARelaunchWhenUnchanged() async throws {
        let first = Harness(Self.context(brainMode: true), systemPushToStart: Self.start)
        await first.registrar.setAlertToken(Self.alert)
        await first.settle()
        let kept = try #require(first.record.value)
        let relaunched = Harness(Self.context(brainMode: true), record: kept, now: Self.now.addingTimeInterval(3600),
                                 systemPushToStart: Self.start)
        await relaunched.registrar.setAlertToken(Self.alert)
        await relaunched.settle()
        #expect(await relaunched.log.sent.isEmpty)
        // Review I-3: the brain holds this body, so Settings says "Pushes: on", and is told so.
        #expect(await relaunched.registrar.lastOutcome == .registered)
        #expect(relaunched.outcomes.value == [.registered])
    }

    /// A 404 to the forget: no push route, so the brain holds nothing of this phone. It stops trying.
    @Test func aForgetAnsweredByNoPushRouteStopsTrying() async throws {
        let harness = Harness(Self.context(brainMode: false), record: CpPushSentRecord(digest: "earlier", at: Self.now),
                              outcome: .notSupported)
        await harness.registrar.nudge()
        await harness.settle()
        #expect(harness.record.value == nil)
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 1)
    }

    /// Once a day the same body goes again, so a brain that lost its file hears from the phone.
    @Test func theSameBodyGoesAgainAfterADay() async throws {
        let first = Harness(Self.context(brainMode: true))
        await first.registrar.setAlertToken(Self.alert)
        await first.settle()
        let kept = try #require(first.record.value)
        let later = Harness(Self.context(brainMode: true), record: kept,
                            now: Self.now.addingTimeInterval(CpPushRegistrar.refreshAfter + 1))
        await later.registrar.setAlertToken(Self.alert)
        await later.settle()
        #expect(await later.log.sent.count == 1)
    }

    /// Brain mode with no token yet, and nothing ever registered: nothing to tell the brain.
    @Test func noTokenAndNothingRegisteredSendsNothing() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.isEmpty)
    }

    /// The record keeps a digest of what was sent, never a token.
    @Test func theRecordKeepsNoToken() throws {
        let registration = CpPushRegistration(deviceId: Self.installId, environment: .sandbox, scope: "scope-home",
                                              alertToken: Self.alert, pushToStartToken: Self.start,
                                              activityTokens: [Self.activity])
        let record = CpPushSentRecord(registration, destination: CpPushDestination(instance: .production, account: "acc_FAKE0001"),
                                      at: Self.now)
        let text = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        for token in [Self.alert, Self.start, Self.activity] { #expect(!text.contains(token)) }
        #expect(record.digest.count == 64)
    }

    /// Outside brain mode nothing changes: tokens are never sent.
    @Test func outsideBrainModeNothingIsSent() async throws {
        let harness = Harness(Self.context(brainMode: false))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.registrar.nudge()
        await harness.settle(sleeps: 2)
        #expect(await harness.log.sent.isEmpty)
    }

    @Test func aFailedRegistrationIsTriedAgainAtTheNextNudge() async throws {
        let harness = Harness(Self.context(brainMode: true), outcome: .failed(HaBrainText.unreachable))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        await harness.log.set(.registered)
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 2)
        #expect(await harness.registrar.lastOutcome == .registered)
    }

    @Test func aNewAccountRegistersAgain() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        harness.context.set(Self.context(brainMode: true, scope: "scope-other"))
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.map(\.scope) == ["scope-home", "scope-other"])
    }

    /// Brain 0.3's migration deletes push-tokens.json, so a body the 0.2 brain took must not
    /// count as sent once the phone talks to its own account: the record names the instance and
    /// the linked account, and a new link clears it.
    @Test func registerOn02ThenPromoteThenLinkSendsAgain() async throws {
        let onLegacy = CpPushContext(brainMode: true, deviceId: Self.installId, environment: .sandbox,
                                     scope: "scope-home", instance: .production, account: nil)
        let harness = Harness(onLegacy)
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        #expect(await harness.log.sent.count == 1, "registered with the 0.2 brain")
        // Promoted to 0.3, not linked yet: the same body, nothing new to say.
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 1)
        // Linked to "Main": the account is new to the record, and the link clears it.
        harness.context.set(CpPushContext(brainMode: true, deviceId: Self.installId, environment: .sandbox,
                                          scope: "scope-home", instance: .production, account: "acc_FAKE0001"))
        await harness.registrar.linkChanged()
        await harness.settle()
        #expect(await harness.log.sent.count == 2, "the register is sent to the linked account at once")
        #expect(harness.record.value != nil)
        // And not again while nothing changes.
        await harness.registrar.nudge()
        await harness.settle()
        #expect(await harness.log.sent.count == 2)
    }

    @Test func theRecordNamesTheInstanceAndAccount() {
        let body = CpPushRegistration(deviceId: Self.installId, environment: .sandbox, scope: "scope-home",
                                      alertToken: Self.alert, pushToStartToken: nil, activityTokens: [])
        let digests = Set([(HaBrainInstance.production, nil), (.production, "acc_FAKE0001"), (.sandbox, nil),
                           (.sandbox, "acc_FAKE0001"), (.production, "acc_FAKE0002")].map { (instance, account: String?) in
            CpPushSentRecord(body, destination: CpPushDestination(instance: instance, account: account),
                             at: Self.now).digest
        })
        #expect(digests.count == 5, "each instance and account is its own record")
    }

    @Test func linkChangedForgetsTheRecordAndSends() async throws {
        let harness = Harness(Self.context(brainMode: true))
        await harness.registrar.setAlertToken(Self.alert)
        await harness.settle()
        await harness.registrar.linkChanged()
        await harness.settle()
        #expect(await harness.log.sent.count == 2, "a new link always registers again")
    }

    // MARK: - What a send came to, and the Settings row (I4, I7)

    @Test("403ShowsHaUserCopy") func forbiddenShowsHaUserCopy() async {
        let outcome = await CpPushSendOutcome.of { throw HaError(HaBrainText.notAllowed, code: 403) }
        #expect(outcome == .failed(HaBrainText.notAllowed))
        let row = CpPushRow.make(notificationsAllowed: true, activitiesEnabled: true, outcome: outcome)
        #expect(row.title == CpPushText.off)
        #expect(row.subtitle == HaBrainText.notAllowed)
        #expect(row.warn)
    }

    @Test func outcomeOfEachReply() async {
        #expect(await CpPushSendOutcome.of { .registered } == .registered)
        #expect(await CpPushSendOutcome.of { .refused("scope must be 1 to 128 printable characters") }
                == .failed(HaBrainText.pushRefused), "the brain's rule is for the log, not the owner")
        #expect(await CpPushSendOutcome.of { throw URLError(.timedOut) } == .failed("Can't reach Home Assistant"))
        #expect(await CpPushSendOutcome.of { throw HaError(HaBrainText.pushNeedsUpdate, code: 404) } == .notSupported)
        // A 0.3 brain's own 404 (its reason) is not "Update Hearth Brain".
        #expect(await CpPushSendOutcome.of { throw HaError(HaBrainText.accountGone, code: 404) }
                == .failed(HaBrainText.accountGone))
        let row = CpPushRow.make(notificationsAllowed: true, activitiesEnabled: true, outcome: .notSupported)
        #expect(row.subtitle == HaBrainText.pushNeedsUpdate)
        #expect(row.warn)
    }

    @Test func settingsRowSaysWhyPushesAreOff() {
        #expect(CpPushRow.make(notificationsAllowed: true, activitiesEnabled: true, outcome: .registered)
                == CpPushRow(title: CpPushText.on, subtitle: CpPushText.onSubtitle, warn: false))
        #expect(CpPushRow.make(notificationsAllowed: false, activitiesEnabled: true, outcome: .registered)
                == CpPushRow(title: CpPushText.off, subtitle: "Allow notifications", warn: true, opensSettings: true))
        #expect(CpPushRow.make(notificationsAllowed: true, activitiesEnabled: false, outcome: .registered)
                == CpPushRow(title: CpPushText.off, subtitle: "Live Activities off", warn: true, opensSettings: true))
        #expect(CpPushRow.make(notificationsAllowed: false, activitiesEnabled: false, outcome: nil).subtitle
                == "Allow notifications · Live Activities off")
        #expect(CpPushRow.make(notificationsAllowed: true, activitiesEnabled: true, outcome: nil)
                == CpPushRow(title: CpPushText.off, subtitle: CpPushText.registering, warn: false))
        // Only a switch on this iPhone opens Settings; the brain's answer does not.
        #expect(!CpPushRow.make(notificationsAllowed: true, activitiesEnabled: true,
                                outcome: .failed(HaBrainText.notAllowed)).opensSettings)
    }
}

// MARK: - Support

/// Runs a registrar against a fake brain, with the debounce held until the test lets it pass.
private struct Harness {
    let context: Box<CpPushContext?>
    let record: Box<CpPushSentRecord?>
    /// Every outcome the registrar announced (`outcomeChanged`), for the Settings row.
    let outcomes: Box<[CpPushSendOutcome?]>
    let log: SentLog
    let sleeper: ManualSleep
    let registrar: CpPushRegistrar
    private let slept: Box<[TimeInterval]>
    var sleeps: [TimeInterval] { slept.value }
    /// The order of holds, sleeps, sends and releases.
    let events: Box<[String]>
    /// How often the registrar reported no push-to-start token after its wait (QA-47).
    let missing: Box<Int>
    let reasons: Box<[CpPushToStartMissing]>

    init(_ context: CpPushContext, record: CpPushSentRecord? = nil, outcome: CpPushSendOutcome = .registered,
         now: Date = CpPushRegistrarTests.now, systemPushToStart: String? = nil) {
        self.init(context, record: record, outcome: outcome, now: now, systemPushToStart: { systemPushToStart })
    }

    init(_ context: CpPushContext, record: CpPushSentRecord? = nil, outcome: CpPushSendOutcome = .registered,
         now: Date = CpPushRegistrarTests.now, systemPushToStart: @escaping @Sendable () -> String?) {
        let box = Box<CpPushContext?>(context), recordBox = Box(record), log = SentLog(outcome)
        let sleeper = ManualSleep(), slept = Box<[TimeInterval]>([]), outcomes = Box<[CpPushSendOutcome?]>([])
        let events = Box<[String]>([]), missing = Box(0), reasons = Box<[CpPushToStartMissing]>([])
        self.context = box; self.record = recordBox; self.log = log; self.sleeper = sleeper; self.slept = slept
        self.outcomes = outcomes; self.events = events; self.missing = missing; self.reasons = reasons
        registrar = CpPushRegistrar(context: { box.value }, send: {
                                        events.set(events.value + ["send"])
                                        return await log.record($0)
                                    },
                                    sent: record, rememberSent: { recordBox.set($0) },
                                    outcomeChanged: { outcomes.set(outcomes.value + [$0]) },
                                    systemPushToStartToken: systemPushToStart, now: { now },
                                    sleep: { seconds in
                                        slept.set(slept.value + [seconds])
                                        events.set(events.value + ["sleep \(seconds)"])
                                        await sleeper.sleep()
                                    },
                                    holdRuntime: {
                                        events.set(events.value + ["hold"])
                                        return { events.set(events.value + ["release"]) }
                                    },
                                    pushToStartMissing: { reason in
                                        missing.set(missing.value + 1)
                                        reasons.set(reasons.value + [reason])
                                        events.set(events.value + ["missing \(reason.rawValue)"])
                                    })
    }

    /// Lets every waiting sleep pass once at least `sleeps` have started (`release` false: only
    /// waits for them), without waiting for a send: a send may itself be waiting.
    func pass(sleeps: Int = 1, release: Bool = true) async {
        while await sleeper.waiting < sleeps { await Task.yield() }
        if release { await sleeper.releaseAll() }
    }

    /// Lets every waiting debounce pass once at least `sleeps` have started, then waits for the send.
    func settle(sleeps: Int = 1) async {
        while await sleeper.waiting < sleeps { await Task.yield() }
        await sleeper.releaseAll()
        await registrar.idle()
    }
}

private actor SentLog {
    private(set) var sent: [CpPushRegistration] = []
    private var outcome: CpPushSendOutcome
    /// A brain that refuses only bodies with a widget token (else takes them).
    private var widgetOnlyRefusal = false
    init(_ outcome: CpPushSendOutcome) { self.outcome = outcome }
    func set(_ next: CpPushSendOutcome) { outcome = next }
    func refuseWidgetTokens() { widgetOnlyRefusal = true }
    func record(_ registration: CpPushRegistration) -> CpPushSendOutcome {
        sent.append(registration)
        if widgetOnlyRefusal { return registration.widgetToken == nil ? .registered : .failed(HaBrainText.pushRefused) }
        return outcome
    }
}

private actor ManualSleep {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { continuations.count }
    func sleep() async { await withCheckedContinuation { continuations.append($0) } }
    func releaseAll() {
        let all = continuations
        continuations = []
        all.forEach { $0.resume() }
    }
}

private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ next: Value) { lock.withLock { stored = next } }
}

/// The App Group record, in memory.
private final class MemoryStorage: CpBrainModeStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    init(_ data: Data? = nil) { self.data = data }
    func read() throws -> Data? { lock.withLock { data } }
    func update(_ body: (Data?) throws -> Data?) throws {
        try lock.withLock { if let next = try body(data) { data = next } }
    }
    func remove() throws { lock.withLock { data = nil } }
}
