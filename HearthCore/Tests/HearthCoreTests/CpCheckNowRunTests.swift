import Foundation
import Testing
@testable import HearthCore

@Suite("Check ChargePoint now: the runs Diagnostics keeps")
struct CpCheckNowRunTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(_ status: String?, auto: Bool = true, signedOut: Bool = false,
                       expired: Bool = false) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: signedOut, account: cpAccount(hasSession: !signedOut, expired: expired),
                       location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil,
                       waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) } ?? .notQueued,
                       charging: nil, autoOn: auto, snoozesLeft: 1)
    }

    private func step(_ action: CpOwnedAction, _ outcome: CpOperationOutcome) -> CpActionRecord {
        CpActionRecord(action: action.rawValue, at: now, requestSent: true, host: "na.chargepoint.com",
                       status: 200, outcome: cpActionOutcomeText(outcome, action: action))
    }

    private func run(at offset: TimeInterval) -> CpCheckNowRun {
        CpCheckNowRun(outcome: .nothingToDo, at: now.addingTimeInterval(offset), phase: "in_line")
    }

    // MARK: Outcome

    @Test("Each outcome reads as one line: time, then what the run did")
    func eachOutcomeText() {
        let time = HearthTimeFormatter.shortTime(now)
        #expect(CpCheckNowRun.make(at: now, state: state("WAITING", auto: false), autoStep: nil, failure: nil).text
                == "\(time) · read only (Auto off)")
        #expect(CpCheckNowRun.make(at: now, state: state("ACCEPT_PENDING"), autoStep: step(.accept, .success), failure: nil).text
                == "\(time) · accepted")
        #expect(CpCheckNowRun.make(at: now, state: state("PASS"), autoStep: step(.snooze, .success), failure: nil).text
                == "\(time) · snoozed")
        #expect(CpCheckNowRun.make(at: now, state: state("WAITING"), autoStep: nil, failure: nil).text
                == "\(time) · nothing to do (in_line)")
        #expect(CpCheckNowRun.make(at: now, state: state(nil), autoStep: nil, failure: nil).text
                == "\(time) · nothing to do (idle)")
        #expect(CpCheckNowRun.make(at: now, state: state(nil, signedOut: true), autoStep: nil, failure: nil).text
                == "\(time) · not signed in")
        #expect(CpCheckNowRun.make(at: now, state: state("WAITING", expired: true), autoStep: nil, failure: nil).text
                == "\(time) · not signed in")
        #expect(CpCheckNowRun.make(at: now, state: state("WAITING"), autoStep: nil, failure: "No response").text
                == "\(time) · failed: No response")
    }

    @Test("A failed read, an unreadable store, or a refused Auto step is a failure with its reason")
    func failures() {
        #expect(CpCheckNowRun.make(at: now, state: nil, autoStep: nil, failure: "shared storage unavailable")
                == CpCheckNowRun(outcome: .failed, at: now, error: "shared storage unavailable"))
        #expect(CpCheckNowRun.make(at: now, state: nil, autoStep: nil, failure: nil).error == "no ChargePoint state")
        let refused = CpCheckNowRun.make(at: now, state: state("ACCEPT_PENDING"), autoStep: step(.accept, .refused("x")), failure: nil)
        #expect(refused.outcome == .failed)
        #expect(refused.error == "Auto accept: ChargePoint refused it")
    }

    @Test("A long error is folded to one short line")
    func shortError() throws {
        let long = String(repeating: "x ", count: 200)
        let error = try #require(CpCheckNowRun(outcome: .failed, at: now, error: long).error)
        #expect(error.count == CP_LIVE_START_ERROR_MAX_CHARACTERS)
        #expect(!error.contains("\n"))
    }

    // MARK: Ordering and cap

    @Test("Runs are kept newest first")
    func newestFirst() {
        let older = run(at: 0), newer = run(at: 60)
        #expect(cpCheckNowRuns(adding: newer, to: [older]) == [newer, older])
        // A run that finishes after a later-started one still lands in time order.
        #expect(cpCheckNowRuns(adding: older, to: [newer]) == [newer, older])
    }

    @Test("Only the last five runs are kept")
    func capAtFive() {
        var runs: [CpCheckNowRun] = []
        for minute in 0..<8 { runs = cpCheckNowRuns(adding: run(at: TimeInterval(minute * 60)), to: runs) }
        #expect(runs.count == CP_CHECK_NOW_RUNS_KEPT)
        #expect(CP_CHECK_NOW_RUNS_KEPT == 5)
        #expect(runs.map(\.at) == (3..<8).reversed().map { now.addingTimeInterval(TimeInterval($0 * 60)) })
    }

    // MARK: Secrets and storage

    @Test("A stored run holds only an outcome, a time, a phase and an error, never the account or host")
    func noSecrets() throws {
        let made = CpCheckNowRun.make(at: now, state: state("ACCEPT_PENDING"), autoStep: step(.accept, .success), failure: nil)
        let data = try JSONEncoder().encode([made])
        let json = try #require(String(data: data, encoding: .utf8))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(Set(object[0].keys).isSubset(of: ["outcome", "at", "phase", "error"]))
        for leak in ["chargepoint.com", "Amazon Day 1", "SEA41", "200"] { #expect(!json.contains(leak)) }
    }

    @Test("Runs survive the App Group round trip")
    func roundTrip() throws {
        let runs = [CpCheckNowRun(outcome: .failed, at: now, phase: "offer", error: "No response"), run(at: -60)]
        #expect(try JSONDecoder().decode([CpCheckNowRun].self, from: JSONEncoder().encode(runs)) == runs)
    }

    // MARK: Diagnostics text

    @Test("Diagnostics lists each run under the Live Activity start line, or says none")
    func diagnosticsLines() {
        let time = HearthTimeFormatter.shortTime(now)
        let none = cpDiagnosticsText(CpDiagnosticsInput(tokenPresent: false, userIDPresent: false, expired: false,
            minutesLeft: nil, lastAttempt: nil, appVersion: "1", build: "2"))
        #expect(none.contains("Live Activity start: none recorded\nCheck ChargePoint now: none recorded"))
        let runs = [CpCheckNowRun(outcome: .accepted, at: now), CpCheckNowRun(outcome: .readOnly, at: now)]
        let text = cpDiagnosticsText(CpDiagnosticsInput(tokenPresent: false, userIDPresent: false, expired: false,
            minutesLeft: nil, lastAttempt: nil, checkNowRuns: runs, appVersion: "1", build: "2"))
        #expect(text.contains("Live Activity start: none recorded\n"
            + "Check ChargePoint now: \(time) · accepted\n"
            + "Check ChargePoint now: \(time) · read only (Auto off)"))
    }
}
