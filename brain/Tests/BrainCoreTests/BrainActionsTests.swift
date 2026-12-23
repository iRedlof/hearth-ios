import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// The action executor (Phase 2 Task 4) against the stub ChargePoint: the right request for each
/// command, the preflight, the shared permits and reply rules, the one retry after a 401, and the
/// watch-only gate. Review Focus 2, 3 and 5.
@Suite struct BrainActionsTests {
    static let location = BrainSettingsTests.location

    // MARK: - Each command, the right request

    struct Case: Sendable, CustomTestStringConvertible {
        let kind: BrainCommandKind
        let minutes: Int?
        let status: String
        let sent: StubChargePoint.Kind
        let method: String
        let url: String
        let note: String
        var testDescription: String { "\(kind.rawValue) → \(url)" }
    }

    static let cases: [Case] = [
        Case(kind: .join, minutes: nil, status: StubBodies.idle, sent: .join, method: "POST",
             url: CpClient.ACCOUNT + "v1/driver/station/waitlist/join", note: "Joined the waitlist"),
        Case(kind: .leave, minutes: nil, status: StubActionBodies.waiting, sent: .leave, method: "DELETE",
             url: CpClient.ACCOUNT + "v1/driver/station/waitlist/leave", note: "Left the waitlist"),
        Case(kind: .accept, minutes: nil, status: StubBodies.acceptPending, sent: .accept, method: "POST",
             url: CpClient.PORTAL + "backend.php/community/acceptV2", note: "Accepted the offer"),
        Case(kind: .snooze, minutes: 10, status: StubBodies.acceptPending, sent: .snooze, method: "POST",
             url: CpClient.PORTAL + "backend.php/community/snoozeV2", note: "Snoozed 10 min"),
        Case(kind: .snooze, minutes: 15, status: StubBodies.acceptPending, sent: .snooze, method: "POST",
             url: CpClient.PORTAL + "backend.php/community/snoozeV2", note: "Snoozed 15 min"),
        Case(kind: .snooze, minutes: 30, status: StubBodies.acceptPending, sent: .snooze, method: "POST",
             url: CpClient.PORTAL + "backend.php/community/snoozeV2", note: "Snoozed 30 min"),
        Case(kind: .snooze, minutes: 60, status: StubBodies.acceptPending, sent: .snooze, method: "POST",
             url: CpClient.PORTAL + "backend.php/community/snoozeV2", note: "Snoozed 60 min"),
        Case(kind: .rejoin, minutes: nil, status: StubActionBodies.snoozed, sent: .unsnooze, method: "POST",
             url: CpClient.PORTAL + "backend.php/community/unsnoozeTheDriver", note: "Rejoined the waitlist"),
        Case(kind: .still, minutes: nil, status: StubActionBodies.prompt(fault: false), sent: .still, method: "POST",
             url: CpClient.PORTAL + "community/process_rehold/1/" + StubActionBodies.promptToken,
             note: "Told ChargePoint you're still here"),
        Case(kind: .still, minutes: nil, status: StubActionBodies.prompt(fault: true), sent: .still, method: "POST",
             url: CpClient.PORTAL + "fr/1/" + StubActionBodies.promptToken, note: "Told ChargePoint you're still here"),
        Case(kind: .done, minutes: nil, status: StubActionBodies.prompt(fault: false), sent: .done, method: "POST",
             url: CpClient.PORTAL + "community/process_rehold/0/" + StubActionBodies.promptToken,
             note: "Told ChargePoint you're done"),
        Case(kind: .done, minutes: nil, status: StubActionBodies.prompt(fault: true), sent: .done, method: "POST",
             url: CpClient.PORTAL + "fr/0/" + StubActionBodies.promptToken, note: "Told ChargePoint you're done"),
    ]

    @Test(arguments: cases) func eachCommandSendsTheRightRequest(_ c: Case) async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: c.status))
        let before = h.stub.requests.count

        let row = try await run(h, c.kind, minutes: c.minutes)

        #expect(row.outcome == "finished")
        #expect(row.note == c.note)
        let actions = h.stub.actionRequests
        try #require(actions.count == 1, "exactly one action call")
        let sent = actions[0]
        #expect(sent.kind == c.sent)
        #expect(sent.request.httpMethod == c.method)
        #expect(sent.request.url?.absoluteString == c.url)
        // The whole kept jar goes with it, as with every brain call.
        #expect(sent.cookie?.contains("auth-session=\(StubChargePoint.authSession)") == true)
        #expect(sent.cookie?.contains("datadome=\(StubChargePoint.dataDome)") == true)
        // CpClient's session headers, as the iPhone sends them.
        #expect(sent.request.value(forHTTPHeaderField: "cp-session-token") == StubChargePoint.coulomb(1))
        #expect(sent.request.value(forHTTPHeaderField: "cp-session-type") == "CP_SESSION_TOKEN")
        #expect(sent.request.value(forHTTPHeaderField: "cp-region") == "NA-US")
        let contentType = sent.request.value(forHTTPHeaderField: "Content-Type")
        let body = sent.request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        switch c.kind {
        case .join:
            #expect(contentType == "application/json")
            let object = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? NSDictionary)
            #expect(object == cpJoinBody(Self.location) as NSDictionary, "the iPhone's join body")
        case .leave:
            #expect(contentType == nil)
            #expect(body.isEmpty)
        case .snooze:
            #expect(contentType == "application/x-www-form-urlencoded")
            #expect(body == "snoozeTime=\((c.minutes ?? 0) * 60)")
        default:
            #expect(contentType == "application/x-www-form-urlencoded")
            #expect(body.isEmpty)
        }
        // Preflight first, the action, then the re-read. The row ends with the action (0.3.12):
        // every call up to it is a step, and the re-read comes after the row is done.
        let made = Array(h.stub.requests.dropFirst(before))
        let actionIndex = try #require(made.firstIndex { $0.kind == c.sent })
        #expect(made.first?.kind == .userStatus, "a preflight read before the action")
        #expect(made[(actionIndex + 1)...].contains { $0.kind == .userStatus }, "a re-read after the action")
        #expect(row.steps.filter { $0.label == "ChargePoint call" }.count == actionIndex + 1)
        #expect(row.steps.first?.label == "Received from Dashboard")
        #expect(row.steps.last?.label == "Finished")
    }

    /// The snooze preflight reads the offer's snoozes left; none left means no snooze.
    @Test func snoozeNeedsASnoozeLeft() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 0)))

        let row = try await run(h, .snooze, minutes: 60)

        #expect(row.outcome == "failed")
        #expect(row.note == "The offer was no longer open, or no snoozes are left")
        #expect(h.stub.count(.snoozeDetail) == 1)
        #expect(h.stub.actionRequests.isEmpty)
    }

    @Test func snoozeTakesOnlyTheOfferedLengths() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let before = h.stub.requests.count

        for minutes in [nil, 0, 5, 9, 11, 45, 61] as [Int?] {
            let row = try await run(h, .snooze, minutes: minutes)
            #expect(row.outcome == "failed")
            #expect(row.note == "Snooze takes 10, 15, 30 or 60 minutes")
        }
        #expect(h.stub.requests.count == before, "no ChargePoint call at all")
    }

    @Test func joinNeedsASavedLocation() async throws {
        let h = try await actingHarness(location: nil)
        defer { h.cleanup() }
        let before = h.stub.requests.count

        let row = try await run(h, .join)

        #expect(row.outcome == "failed")
        #expect(row.note == "No location is saved; pick one first")
        #expect(h.stub.requests.count == before)
    }

    // MARK: - Preflight (Review Focus 3)

    @Test func preflightRefusesWhenPhaseChanged() async throws {
        let refusals: [(BrainCommandKind, String, String)] = [
            (.accept, StubActionBodies.waiting, "The offer was no longer open"),
            (.accept, StubBodies.idle, "The offer was no longer open"),
            (.still, StubBodies.acceptPending, "The offer was no longer open"),
            (.done, StubActionBodies.prompt(fault: false, secondsLeft: -30), "The offer was no longer open"),
            (.snooze, StubActionBodies.waiting, "The offer was no longer open, or no snoozes are left"),
            (.join, StubActionBodies.waiting, "Already in line, or ChargePoint can't take a join now"),
            (.leave, StubBodies.idle, "Not in line"),
            (.rejoin, StubActionBodies.waiting, "Not snoozed, so there is nothing to rejoin"),
        ]
        for (kind, status, note) in refusals {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: status))

            let row = try await run(h, kind, minutes: kind == .snooze ? 15 : nil)

            #expect(row.outcome == "failed", "\(kind)")
            #expect(row.note == note, "\(kind)")
            #expect(h.stub.actionRequests.isEmpty, "no action call for \(kind)")
        }
    }

    /// A rejoin aimed at an empty line (`NOT_QUEUED`, no stations) is a read that says whether the line
    /// is empty, and can never act (QA-268): only an empty line gets past the target, and there is
    /// nothing to rejoin there. A place in line, or a line that isn't known, is another answer.
    @Test func aRejoinAimedAtAnEmptyLineTellsItFromEveryOtherState() async throws {
        let empty = "Not snoozed, so there is nothing to rejoin"
        let other = "The offer changed — check again"
        let answers: [(String, String, String)] = [
            ("empty", StubBodies.idle, empty),
            ("charging, the line said to be empty", Self.chargingNotQueued, empty),
            // Read as idle, as everywhere but in Leave's words.
            ("stations without a state", Self.stationsWithoutState, empty),
            // ChargePoint leaves the line out while charging: it isn't known to be empty.
            ("charging, the line left out", StubAutoBodies.charging, other),
            ("unknown state", StubAutoBodies.unknownPhase, other),
            ("waiting", StubActionBodies.waiting, other),
            ("pending", StubAutoBodies.pending, other),
            ("snoozed", StubActionBodies.snoozed, other),
            ("account-wide countdown", StubActionBodies.accountWideCountdown, other),
            ("offer", StubBodies.acceptPending, other),
            ("held", StubAutoBodies.held(now: t0, secondsLeft: 600), other),
            ("still-here prompt", StubActionBodies.prompt(fault: false), other),
            ("waiting while charging", Self.waitingWhileCharging, other),
        ]
        for (name, status, note) in answers {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: status))

            let row = try await run(h, .rejoin, target: CommandTarget(phase: "NOT_QUEUED", stationIds: []))

            #expect(row.outcome == "failed", "\(name)")
            #expect(row.note == note, "\(name)")
            #expect(h.stub.actionRequests.isEmpty, "no action call for \(name)")
        }
    }

    /// Leave says "Not in line" only when ChargePoint's reply shows an empty line (QA-268). A line it
    /// can't read, or a place beside a charging session (which it may not leave), is never called empty.
    @Test func leaveSaysNotInLineOnlyForAnEmptyLine() async throws {
        let unknown = "Can't tell if you're in line. Check ChargePoint."
        let answers: [(String, String, String)] = [
            ("empty", StubBodies.idle, "Not in line"),
            ("charging, the line said to be empty", Self.chargingNotQueued, "Not in line"),
            ("no stations and no state", #"{"user_status":{"waitlist":{"stations":[]}}}"#, "Not in line"),
            ("unknown state", StubAutoBodies.unknownPhase, unknown),
            ("stations without a state", Self.stationsWithoutState, unknown),
            ("stations, the state not text",
             #"{"user_status":{"waitlist":{"state":{"state":5},"stations":[{"deviceId":13104611}]}}}"#, unknown),
            ("charging, the line left out", StubAutoBodies.charging, unknown),
            ("waiting while charging", Self.waitingWhileCharging, unknown),
        ]
        for (name, status, note) in answers {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: status))

            let row = try await run(h, .leave)

            #expect(row.outcome == "failed", "\(name)")
            #expect(row.note == note, "\(name)")
            #expect(h.stub.actionRequests.isEmpty, "\(name)")
        }
    }

    /// Only Leave's words change for stations without a state: everywhere else they read as idle, as before,
    /// so a join that works today still goes.
    @Test func stationsWithoutAStateDoNotStopAJoin() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: Self.stationsWithoutState))

        _ = try await run(h, .join)

        #expect(h.stub.actionRequests.count == 1, "the join is sent")
        #expect(await h.runtime.auto.lastIdentity?.phase == "NOT_QUEUED")
        #expect(await h.runtime.spot == nil)
    }

    /// The shape's real rate isn't known: the log says when it starts and how many replies it lasted, and
    /// nothing of what they named.
    @Test func stationsWithoutAStateAreCountedInTheLog() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        func told() -> [String] { h.logs.lines.filter { $0.contains("stations-without-state") } }
        #expect(told().isEmpty, "an ordinary reply says nothing")
        for _ in 0..<3 { await h.runtime.observe(.ok(code: 200, body: Self.stationsWithoutState)) }
        #expect(told().count == 1)
        await h.runtime.observe(.ok(code: 200, body: StubBodies.idle))
        await h.runtime.observe(.ok(code: 200, body: StubBodies.idle))
        let lines = told()
        try #require(lines.count == 2)
        #expect(lines[0].hasSuffix("Reply shape stations-without-state: 1"))
        #expect(lines[1].hasSuffix("Reply shape stations-without-state: ended after 3"))
        #expect(!lines.contains { $0.contains("13104611") || $0.contains("MG") })
    }

    /// Chargers named in line, with no word on the state.
    private static let stationsWithoutState =
        #"{"user_status":{"waitlist":{"stations":[{"deviceId":13104611,"name":"MG MG-7 P2"}]}}}"#

    /// Charging, and explicitly not in line.
    private static let chargingNotQueued = #"{"user_status":{"charging":{"state":"in_use","sessionId":987654},"#
        + #""waitlist":{"state":"NOT_QUEUED"}}}"#

    /// Waiting in line while a session charges.
    private static let waitingWhileCharging = #"{"user_status":{"charging":{"state":"in_use","sessionId":987654},"#
        + #""waitlist":{"state":{"state":"WAITING"},"stations":[{"deviceId":13104611,"name":"MG MG-7 P2"}]}}}"#

    /// ChargePoint's account-wide auto-snooze countdown names no charger: nothing acts on it (the
    /// iPhone's rule, `cpHasActionableQueue`), although its phase alone would allow leave/rejoin.
    @Test func accountWideSnoozeCountdownIsNotActionable() async throws {
        for kind: BrainCommandKind in [.leave, .rejoin] {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.accountWideCountdown))

            let row = try await run(h, kind)

            #expect(row.outcome == "failed", "\(kind)")
            #expect(row.note == "No live waitlist entry", "\(kind)")
            #expect(h.stub.actionRequests.isEmpty, "no action call for \(kind)")
        }
    }

    /// An offer token with characters a URL path segment cannot hold is sent with those encoded
    /// once, still one path segment (`cpTokenPathSegment`); it never reaches a log.
    @Test func aTokenNeedingEncodingIsSentAsOneSegment() async throws {
        for (kind, prefix) in [(BrainCommandKind.still, "/community/process_rehold/1/"),
                               (.done, "/community/process_rehold/0/")] {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.prompt(fault: false, token: "a/b?c")))

            let row = try await run(h, kind)

            #expect(row.outcome == "finished", "\(kind): \(row.note)")
            let sent = try #require(h.stub.actionRequests.first?.request.url)
            #expect(URLComponents(url: sent, resolvingAgainstBaseURL: false)?.percentEncodedPath
                .hasSuffix(prefix + "a%2Fb%3Fc") == true, "\(sent.absoluteString.count)")
            #expect(!h.logs.lines.contains { $0.contains("a/b?c") })
        }
        let h = try await actingHarness()
        defer { h.cleanup() }
        let offer = StubBodies.acceptPending.replacingOccurrences(of: StubActionBodies.offerToken, with: "x y")
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 2, token: "x y")))
        let row = try await run(h, .snooze, minutes: 15)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.snooze) == 1)
        let detail = try #require(h.stub.requests(.snoozeDetail).last?.request.url)
        #expect(URLComponents(url: detail, resolvingAgainstBaseURL: false)?.percentEncodedPath
            .hasSuffix("/get_notification_detail/x%20y") == true)
    }

    /// A token too long to be a path segment (`cpTokenMaxLength`) is never sent.
    @Test func anUnusableTokenIsNotSent() async throws {
        let long = String(repeating: "a", count: cpTokenMaxLength + 1)
        for kind: BrainCommandKind in [.still, .done] {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.prompt(fault: false, token: long)))

            let row = try await run(h, kind)

            #expect(row.outcome == "failed")
            #expect(row.note == "Not sent — ChargePoint's reply wasn't usable")
            #expect(h.stub.actionRequests.isEmpty)
            #expect(h.logs.lines.contains { $0.contains("not sent") && $0.contains("token") })
            #expect(!h.logs.lines.contains { $0.contains(long) })
        }
        let h = try await actingHarness()
        defer { h.cleanup() }
        let offer = StubBodies.acceptPending.replacingOccurrences(of: StubActionBodies.offerToken, with: long)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        let row = try await run(h, .snooze, minutes: 15)
        #expect(row.note == "Not sent — ChargePoint's reply wasn't usable")
        #expect(h.stub.count(.snoozeDetail) == 0)
        #expect(h.stub.actionRequests.isEmpty)
    }

    /// A request that provably never reached the transport is refused as not sent, never uncertain.
    @Test func aRequestThatNeverLeftIsNotSent() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        let never = CpActionCall(action: .accept, host: .portal, name: "accept") { _ in throw URLError(.badURL) }

        let (verdict, code) = await h.runtime.sendAction(never)

        #expect(verdict == .refused(CP_ACTION_NOT_SENT))
        #expect(code == nil)
        let sentBefore = h.stub.requests.count
        let reached = CpActionCall(action: .accept, host: .portal, name: "accept") { try await $0.accept() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        let (uncertain, _) = await h.runtime.sendAction(reached)
        #expect(uncertain == .uncertain(CP_ACTION_UNCERTAIN), "once it may have left, no reply is uncertain")
        #expect(h.stub.requests.count == sentBefore + 1)
    }

    /// A preflight that cannot be read sends nothing.
    @Test func anUnreadablePreflightSendsNothing() async throws {
        for reply: StubChargePoint.Reply in [.offline(.timedOut), .http(500, body: "{}"), .http(200, body: "not json")] {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, reply)

            let row = try await run(h, .accept)

            #expect(row.outcome == "failed")
            #expect(row.note == "Couldn't check ChargePoint first; nothing was sent")
            #expect(h.stub.actionRequests.isEmpty)
        }
    }

    // MARK: - A 401 during an action (Review Focus 2)

    @Test func portalLapseDuringAcceptRetriesOnce() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.stub.script(.accept, [.http(401, body: "{}")])
        let logins = h.stub.count(.login)

        let row = try await run(h, .accept)

        #expect(row.outcome == "finished")
        #expect(row.note == "Accepted the offer")
        #expect(h.stub.count(.accept) == 2, "the refused accept, then one retry")
        #expect(h.stub.count(.login) == logins + 1, "one sign-in, at once")
        // The retry went on the new session, after a fresh preflight.
        let accepts = h.stub.requests(.accept)
        #expect(accepts[1].cookie?.contains(StubChargePoint.coulomb(2)) == true)
        let kinds = h.stub.requests.map(\.kind)
        let firstAccept = try #require(kinds.firstIndex(of: .accept))
        let secondAccept = try #require(kinds.lastIndex(of: .accept))
        #expect(kinds[firstAccept..<secondAccept].contains(.login))
        #expect(kinds[firstAccept..<secondAccept].contains(.userStatus), "preflight again before the retry")
        #expect(row.steps.contains { $0.detail?.hasPrefix("login host · sign in · 200") == true })
    }

    /// A second 401 on the brand-new session stops: no third accept. It is still a lapse the
    /// sign-in machine hears (Phase 1 rule), never a retry.
    @Test func portalLapseTwiceStops() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.stub.script(.accept, [.http(401, body: "{}"), .http(401, body: "{}")])
        let logouts = try h.events(kind: "logout").count

        let row = try await run(h, .accept)

        #expect(row.outcome == "failed")
        #expect(row.note == "ChargePoint replied 401")
        #expect(h.stub.count(.accept) == 2, "no third accept")
        let lapses = try h.events(kind: "logout").dropFirst(logouts)
        #expect(lapses.count == 2, "both 401s reach the machine")
        #expect(lapses.allSatisfy { $0.contains("portal") })
    }

    /// An account host that lapsed earlier is signed in before the preflight, so no sign-in sits
    /// between the re-read and the send; its 401 then gets no second sign-in.
    @Test func aLapsedAccountSignsInBeforeThePreflight() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        _ = await h.runtime.lapse(.account)
        let before = h.stub.requests.count
        h.stub.script(.join, [.http(401, body: "{}")])

        let row = try await run(h, .join)

        let kinds = h.stub.requests.dropFirst(before).map(\.kind)
        #expect(kinds.first == .login, "signed in first")
        let join = try #require(kinds.firstIndex(of: .join))
        #expect(kinds[kinds.startIndex..<join].filter { $0 == .login }.count == 1)
        #expect(kinds[kinds.index(before: join)] == .userStatus, "the re-read is the last call before the send")
        #expect(kinds.filter { $0 == .login }.count == 1, "at most one sign-in per action")
        #expect(h.stub.count(.join) == 1)
        #expect(row.outcome == "failed")
    }

    /// The retry's preflight shows the offer gone (accepted elsewhere): no second accept.
    @Test func theRetryPreflightsAgain() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.acceptPending), .http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        h.stub.script(.accept, [.http(401, body: "{}")])

        let row = try await run(h, .accept)

        #expect(row.outcome == "failed")
        #expect(row.note == "The offer was no longer open")
        #expect(h.stub.count(.accept) == 1)
    }

    /// The account host (join, leave) signs in after its 401 too, and retries once, when the
    /// session it refused is not brand-new.
    @Test func accountLapseDuringJoinRetriesOnce() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.clock.advance(ReadPolicy.freshSession + 60)
        h.stub.script(.join, [.http(401, body: "{}")])
        let logins = h.stub.count(.login)

        let row = try await run(h, .join)

        #expect(row.outcome == "finished")
        #expect(h.stub.count(.join) == 2)
        #expect(h.stub.count(.login) == logins + 1)
    }

    // MARK: - New sessions refused (incident 2026-12-10, brain 0.2.13)

    /// A 401 from the account host on a session signed in under 5 minutes ago: ChargePoint is
    /// refusing new sessions, so signing in again would only burn the cap and trip DataDome.
    @Test func aBrandNewSessionRefusedByTheAccountHostIsNotSignedInAgain() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        #expect(ReadPolicy.freshSession == 300)
        h.stub.script(.join, [.http(401, body: "{}")])
        let logins = h.stub.count(.login)

        let row = try await run(h, .join)

        #expect(row.outcome == "failed")
        #expect(row.note == "ChargePoint is refusing new sessions; the brain will try again at 9:10 AM")
        #expect(h.stub.count(.login) == logins, "no futile re-sign-in")
        #expect(h.stub.count(.join) == 1)

        // While marked, the next tap fails the same way without calling ChargePoint again.
        let again = try await run(h, .join)
        #expect(again.note == row.note)
        #expect(h.stub.count(.join) == 1)
        #expect(h.stub.count(.login) == logins)
    }

    /// The retry's 401 on the session just signed in for it marks the host too: one sign-in, and
    /// the owner is told when the brain tries again.
    @Test func aRetryRefusedOnItsNewSessionMarksTheHost() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.clock.advance(ReadPolicy.freshSession + 60)
        h.stub.script(.join, [.http(401, body: "{}"), .http(401, body: "{}")])
        let logins = h.stub.count(.login)

        let row = try await run(h, .join)

        #expect(row.outcome == "failed")
        #expect(row.note == "ChargePoint is refusing new sessions; the brain will try again at 9:16 AM")
        #expect(h.stub.count(.login) == logins + 1)
        #expect(h.stub.count(.join) == 2)
    }

    /// The mark clears with the next good account read; actions then go out again.
    @Test func theMarkClearsOnTheNextGoodAccountRead() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.script(.join, [.http(401, body: "{}")])
        _ = try await run(h, .join)

        await h.runFor(31 * 60) // the account read at +30 min signs in and succeeds
        #expect(await h.runtime.accountBackoffUntil == nil)

        let row = try await run(h, .join)
        #expect(row.outcome == "finished")
    }

    /// When the sign-in after the 401 fails, nothing more is sent.
    @Test func aFailedSignInAfterTheLapseSendsNothingMore() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.stub.script(.accept, [.http(401, body: "{}")])
        h.stub.script(.login, [.offline(.timedOut)])

        let row = try await run(h, .accept)

        #expect(row.outcome == "failed")
        #expect(row.note == "ChargePoint signed the brain out and it couldn't sign in again; nothing was sent")
        #expect(h.stub.count(.accept) == 1)
    }

    // MARK: - Uncertain and refused replies (Review Focus 5)

    @Test func uncertainAcceptIsNotRetried() async throws {
        let uncertain: [StubChargePoint.Reply] = [
            .offline(.timedOut), .http(500, body: "{}"), .http(200, body: "not json"), .http(302, body: ""),
        ]
        for reply in uncertain {
            let h = try await actingHarness()
            defer { h.cleanup() }
            h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
            h.stub.setDefault(.accept, reply)
            let logins = h.stub.count(.login)

            let row = try await run(h, .accept)

            #expect(row.outcome == "failed")
            #expect(row.note == CP_ACTION_UNCERTAIN)
            #expect(h.stub.count(.accept) == 1, "never retried")
            #expect(h.stub.count(.login) == logins)
            let kinds = h.stub.requests.map(\.kind)
            let accept = try #require(kinds.firstIndex(of: .accept))
            #expect(kinds[(accept + 1)...].first == .userStatus, "re-read at once")
        }
    }

    @Test func aRefusedAcceptIsNotRetried() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))

        let row = try await run(h, .accept)

        #expect(row.outcome == "failed")
        #expect(row.note == "ChargePoint refused the request")
        #expect(h.stub.count(.accept) == 1)
        let kinds = h.stub.requests.map(\.kind)
        let accept = try #require(kinds.firstIndex(of: .accept))
        #expect(kinds[(accept + 1)...].first == .userStatus, "re-read at once")
    }

    // MARK: - Watch-only (the runtime gate)

    /// `joinAuto` (0.3.11) under watch-only: refused with the join's note, before boot and after it,
    /// with no ChargePoint call at all and no run (so no Auto) started.
    @Test func watchOnlyRefusesJoinAutoWithNoCall() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        h.stub.confirmActions()
        let early = try await run(h, .joinAuto)
        #expect(early.outcome == "failed")
        #expect(early.note == "Watch-only is on; nothing was sent to ChargePoint")
        #expect(h.stub.requests.isEmpty, "before boot: nothing at all")

        await h.runtime.tick()
        var settings = await h.runtime.settings
        settings.location = Self.location
        try await h.runtime.saveSettings(settings)
        #expect(await h.runtime.settings.watchOnly, "on by default")
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let before = h.stub.requests.count
        let row = try await run(h, .joinAuto)
        #expect(row.outcome == "failed")
        #expect(row.note == "Watch-only is on; nothing was sent to ChargePoint")
        #expect(h.stub.requests.count == before, "no ChargePoint call")
        #expect(h.stub.actionRequests.isEmpty)
        #expect(await h.runtime.runRecord == nil, "no run, so no Auto")
    }

    @Test func watchOnlyOnMeansNoActionCall() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        h.stub.confirmActions()
        // Before boot nothing is known: watch-only.
        for kind in BrainCommandKind.acting {
            let row = try await run(h, kind, minutes: 15)
            #expect(row.outcome == "failed")
            #expect(row.note == "Watch-only is on; nothing was sent to ChargePoint")
        }
        #expect(h.stub.requests.isEmpty)

        await h.runtime.tick()
        var settings = await h.runtime.settings
        settings.location = Self.location
        try await h.runtime.saveSettings(settings)
        #expect(await h.runtime.settings.watchOnly, "on by default")
        let statuses = [StubBodies.idle, StubActionBodies.waiting, StubBodies.acceptPending, StubActionBodies.snoozed,
                        StubActionBodies.prompt(fault: false)]
        for status in statuses {
            h.stub.setDefault(.userStatus, .http(200, body: status))
            let before = h.stub.requests.count
            for kind in BrainCommandKind.acting {
                let row = try await run(h, kind, minutes: 15)
                #expect(row.outcome == "failed")
                #expect(row.note == "Watch-only is on; nothing was sent to ChargePoint")
            }
            #expect(h.stub.requests.count == before, "no ChargePoint call at all")
        }
        #expect(h.stub.actionRequests.isEmpty)
    }

    /// Watch-only turned on while the preflight runs: the action is still not sent.
    @Test func watchOnlyTurnedOnDuringThePreflightStopsTheSend() async throws {
        for kind in BrainCommandKind.acting {
            let h = try await actingHarness()
            defer { h.cleanup() }
            let status = switch kind {
            case .join, .joinAuto: StubBodies.idle
            case .leave: StubActionBodies.waiting
            case .rejoin: StubActionBodies.snoozed
            case .still, .done: StubActionBodies.prompt(fault: false)
            case .stop: PhoneStub.chargingStatus
            default: StubBodies.acceptPending
            }
            h.stub.setDefault(.userStatus, .http(200, body: status))
            h.stub.setDefault(.chargingDetail, .http(200, body: PhoneStub.chargingDetail))
            let runtime = h.runtime
            await runtime.setActionSendHook { try? await runtime.setWatchOnly(true) }

            let row = try await run(h, kind, minutes: 15)

            #expect(row.outcome == "failed", "\(kind)")
            #expect(row.note == "Watch-only is on; nothing was sent to ChargePoint", "\(kind)")
            #expect(h.stub.actionRequests.isEmpty, "\(kind)")
        }
    }

    /// Commands that make no ChargePoint action never reach the action endpoints.
    @Test func nonActingCommandsSendNothing() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        let before = h.stub.requests.count
        for kind in BrainCommandKind.allCases where kind.action == nil && kind != .signIn
            && !BrainCommandKind.auto.contains(kind) {
            let row = try await run(h, kind)
            #expect(row.outcome == "failed")
        }
        #expect(h.stub.requests.count == before)
    }

    // MARK: - No secrets

    @Test func noSecretsInTheSteps() async throws {
        let h = try await actingHarness()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        _ = try await run(h, .snooze, minutes: 15)
        h.stub.script(.accept, [.http(401, body: "{}")])
        _ = try await run(h, .accept)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.prompt(fault: true)))
        _ = try await run(h, .still)
        _ = try await run(h, .join)

        let rows = try await h.store.requests(filter: "all", limit: 50)
        #expect(rows.count == 4)
        let dump = String(decoding: try BrainJSON.encoder(timeZone: losAngeles).encode(rows), as: UTF8.self)
            + (try h.events(kind: "call")).joined() + (try h.events(kind: "error")).joined()
            + h.logs.lines.joined(separator: "\n")
        let secrets = [StubAccount.email, StubAccount.password, StubChargePoint.authSession, StubChargePoint.dataDome,
                       StubActionBodies.offerToken, StubActionBodies.promptToken]
            + (1...3).flatMap { [StubChargePoint.session($0), StubChargePoint.ssoSession($0), StubChargePoint.coulomb($0)] }
        for secret in secrets { #expect(!dump.contains(secret), "\(secret) leaked") }
        #expect(!dump.contains(Redactor.mask), "nothing secret reached the row, even redacted")
    }

    // MARK: - Helpers

    /// Booted and signed in, watch-only off, with a saved location; every action confirms.
    private func actingHarness(location: CpLocation? = BrainActionsTests.location) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make()
        h.stub.confirmActions()
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        var settings = await h.runtime.settings
        settings.location = location
        try await h.runtime.saveSettings(settings)
        #expect(await h.runtime.actsAllowed)
        return h
    }

    /// Receives `kind` (the durable receive), runs it and returns its row.
    private func run(_ h: RuntimeHarness, _ kind: BrainCommandKind, minutes: Int? = nil,
                     target: CommandTarget? = nil,
                     sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: .dashboard, kind: kind, minutes: minutes, target: target,
                                   stopTarget: kind == .stop ? StopTarget(sessionId: PhoneStub.sessionId) : nil)
        #expect(try await h.runtime.acceptCommand(command), sourceLocation: sourceLocation)
        await h.runtime.runCommand(command)
        // Every row of a test shares the manual clock's one time, so the log's newest-first order is
        // by id among them: past 50 rows the newest may fall outside a page of 50 (9 acting kinds ×
        // 6 passes is 54 in `watchOnlyOnMeansNoActionCall`). The row is looked for among all of them.
        let rows = try await h.store.requests(filter: "all", limit: 500)
        return try #require(rows.first { $0.id == command.requestId }, sourceLocation: sourceLocation)
    }
}
