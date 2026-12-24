import Foundation
import HearthCore
import Testing
@testable import HearthKit

/// QA-186 and F-106d: every card tells a real sign-out ("Sign in") from Home Assistant being unavailable
/// (↻), by the one rule, `haSignedOut`. The Thermostat counted only a 401, so a token 400 or 403 hid it.
@Suite("Signed out or unavailable, the same on every card")
struct HaSignedOutWidgetsTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let config: HaConfig = {
        var c = HaConfig(baseUrl: "https://example.com", token: "fixture", entityId: "alarm_control_panel.home", climateId: "climate.room")
        c.lockId = "lock.front"
        return c
    }()
    /// As the token call words them (`HaTokenFailureTests`), then as an API call does.
    static let signOuts = [HaError("Signed out: sign in again", code: 400), HaError("Signed out: sign in again", code: 403),
                           HaError("Signed out: sign in again", code: 401), HaError("Sign-in rejected: check the token", code: 401)]
    static let outages = [400, 401, 403, 404, 429, 502, 503, 200].map { HaError(HaClientText.unavailable, code: $0) }

    static func thermostat(_ error: HaError, reasons: Bool = true) async -> ThermostatSnapshot {
        let result = await fetchThermostatReadings(config, now: t0, request: { _ in throw error })
        let failures = result.errors.mapValues { HaStateFailure(message: $0, checkedAt: t0, reason: .other) }
        let reasoned = failures.reduce(into: [String: HaStateFailure]()) { all, one in
            all[one.key] = HaStateFailure(message: one.value.message, checkedAt: t0,
                                          reason: reasons ? result.failureReasons[one.key] ?? .other : .other)
        }
        return thermostatEnvelope(HaStoreSnapshot(config: config, scope: "s", readings: [:], failures: reasoned), now: t0).snapshot
    }

    @Test("A real sign-out: every card says Sign in", arguments: signOuts)
    func signedOut(error: HaError) async {
        for reasons in [true, false] {   // false: stored before this build, or read by a command
            let thermostat = await Self.thermostat(error, reasons: reasons)
            #expect(thermostat.needsSignIn && thermostat.needsSettings && thermostat.status == "Sign in again")
        }
        let car = await fetchCarReadings(Self.config, now: Self.t0, request: { throw error }).snapshot(now: Self.t0)
        #expect(car.needsSignIn && car.chargeLine == "Sign in again")
        let alarm = await fetchAlarmReadings(Self.config, now: Self.t0, request: { _ in throw error }).snapshot(now: Self.t0)
        #expect(alarm.needsSignIn && alarm.needsSettings)
        // Activity, Batteries, Quick, Favourites and Lights.
        #expect(panelPrompt(state: .failed, error: tileReadError(error), hasItems: true, choice: "", empty: "")?.action == .signIn)
        #expect(pickerFailureText(error) == error.message)
    }

    @Test("Home Assistant unavailable, or a proxy's page: no card says Sign in or Settings", arguments: outages)
    func unavailable(error: HaError) async {
        let thermostat = await Self.thermostat(error)
        #expect(!thermostat.needsSignIn && !thermostat.needsSettings && thermostat.status == "Check failed")
        let car = await fetchCarReadings(Self.config, now: Self.t0, request: { throw error }).snapshot(now: Self.t0)
        #expect(!car.needsSignIn && !car.needsSettings && car.error == HaClientText.unavailable)
        let alarm = await fetchAlarmReadings(Self.config, now: Self.t0, request: { _ in throw error }).snapshot(now: Self.t0)
        #expect(!alarm.needsSignIn && !alarm.needsSettings)
        #expect(panelPrompt(state: .failed, error: tileReadError(error), hasItems: true, choice: "", empty: "") == nil)
        #expect(pickerFailureText(error) == PickerText.cantReach)
    }

    @Test("A missing thermostat still goes to Settings")
    func missingEntity() async {
        let snapshot = await Self.thermostat(HaError("Not found: check the entity", code: 404))
        #expect(!snapshot.needsSignIn && snapshot.needsSettings)
    }

    @Test("A command answered 5xx is still an unknown delivery; a 4xx is a refusal")
    func delivery() {
        #expect(widgetSendFailure(HaError(HaClientText.unavailable, code: 503)) == .deliveryUnknown)
        #expect(widgetSendFailure(HaError("Home Assistant replied 400", code: 400)) == .refused("Home Assistant replied 400"))
    }

    @Test("No file keeps its own copy of the rule")
    func oneRule() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var copies: [String] = []
        for folder in ["HearthKit/Sources", "Shared", "Hearth", "HearthWidgets"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                if source.contains(".code == 401") || source.contains(".code == 403") { copies.append(file.lastPathComponent) }
            }
        }
        #expect(copies == [])
    }

    @Test("A command answered 401 is read before anything is said, whether or not the sign-in could be renewed (QA-193, QA-292)")
    func notSentCommand() async throws {
        let failure = HaError(HaClientText.notSent, code: 401)
        #expect(widgetSendFailure(failure) == .refusedNotSent)
        for message in [HaClientText.unavailable, "Can't reach Home Assistant", "Signed out: sign in again"] {
            #expect(widgetSendFailure(HaError(message, code: 401)) == .refusedNotSent)
        }
        await #expect(throws: failure) {
            try await widgetSendClassifying({ throw failure }, unknown: { Issue.record("its delivery is known") })
        }
    }

    @Test("A brain command answered 401 signed out: one reading, and when that is refused too nothing says how it ended (QA-292)")
    func brainCommandSignedOut() async {
        let signedOut = HaError("Signed out: sign in again", code: 401), reads = LoginReads()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in throw signedOut }, snapshotJson: { await reads.add(); throw signedOut })
        let result = await CpBrainCommandRun.run(CpBrainCommandRequest(word: "autoOn", minutes: nil, feedbackName: "autoOn"), target: nil, calls: calls)
        #expect(result == .failed(CpBrainCommandText.timeout))
        #expect(await reads.count == 1, "a dead sign-in isn't asked again and again")
        // The card's own read asks for the sign-in, also with this command's line on it.
        let notice = CpBrainNotice.haSignIn(from: nil, checkedAt: .now)
        let feedback = CpBrainCommandFeedback(scope: "s", command: "join", requestId: CpBrainCommandRequest.newRequestId(), startedAt: .now - 3, endedAt: .now,
                                              failure: CpBrainCommandText.timeout, done: false)
        let card = feedback.applied(to: notice, now: .now)
        #expect(card.bigAnswer == "Sign in" && card.setupSentence == CpBrainText.haSignIn && card.actionLabel == notice.actionLabel)
    }
}

private actor LoginReads { private(set) var count = 0; func add() { count += 1 } }
