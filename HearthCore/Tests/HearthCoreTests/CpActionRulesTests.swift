import Foundation
import Testing
@testable import HearthCore

/// The ChargePoint action rules the iPhone and the Linux brain share: when an action is permitted
/// against a read, and what one mutation reply means. One source of truth (Phase 2 ruling P5).
@Suite("ChargePoint action permits")
struct CpActionPermitsTests {
    private let now = Date(timeIntervalSince1970: 1_000)
    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }

    private func observation(_ phase: String, token: String? = nil, deadlineMs: Int64? = nil,
                             sessionID: Int64? = nil, snoozesLeft: Int? = nil,
                             canStop: Bool? = nil) -> CpObservation {
        let charging = canStop.map { CpCharging(sessionId: sessionID ?? 42, powerKw: nil, energyKwh: nil,
                                                minutes: nil, canStop: $0) }
        return CpObservation(provider: CpProviderReading(charging: charging, snoozesLeft: snoozesLeft),
            identity: CpObservedIdentity(phase: phase, stationIDs: [], token: token, deviceID: nil,
                port: nil, startMs: nil, deadlineMs: deadlineMs, sessionID: sessionID))
    }

    @Test("Join needs NOT_QUEUED and no charging session")
    func joinNeedsNotQueued() {
        #expect(cpPermits(.join, observation: observation("NOT_QUEUED"), now: now))
        #expect(!cpPermits(.join, observation: observation("NOT_QUEUED", sessionID: 7), now: now))
        #expect(!cpPermits(.join, observation: observation("IN_QUEUE"), now: now))
        #expect(!cpPermits(.join, observation: observation("UNKNOWN"), now: now))
    }

    @Test("Leave and resume need a known queue entry without a session; resume refuses CHARGING")
    func leaveAndResume() {
        #expect(cpPermits(.leave, observation: observation("IN_QUEUE"), now: now))
        #expect(!cpPermits(.leave, observation: observation("NOT_QUEUED"), now: now))
        #expect(!cpPermits(.leave, observation: observation("IN_QUEUE", sessionID: 7), now: now))
        #expect(cpPermits(.resume, observation: observation("IN_QUEUE"), now: now))
        #expect(!cpPermits(.resume, observation: observation("CHARGING"), now: now))
    }

    @Test("Unsnooze needs PASS and no session")
    func unsnoozeNeedsPass() {
        #expect(cpPermits(.unsnooze, observation: observation("PASS"), now: now))
        #expect(!cpPermits(.unsnooze, observation: observation("PASS", sessionID: 7), now: now))
        #expect(!cpPermits(.unsnooze, observation: observation("IN_QUEUE"), now: now))
    }

    @Test("Accept needs ACCEPT_PENDING only: no token, port or deadline is demanded")
    func acceptNeedsOfferPhaseOnly() {
        #expect(cpPermits(.accept, observation: observation("ACCEPT_PENDING"), now: now))
        #expect(!cpPermits(.accept, observation: observation("PENDING_PLUG_IN"), now: now))
        #expect(!cpPermits(.accept, observation: observation("PASS"), now: now))
    }

    @Test("Snooze needs an offer or plug-in phase and no explicit 0 left (QA-104: an unknown count snoozes)")
    func snoozeNeedsAllowance() {
        for phase in ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"] {
            #expect(cpPermits(.snooze, observation: observation(phase, snoozesLeft: 1), now: now))
            #expect(!cpPermits(.snooze, observation: observation(phase, snoozesLeft: 0), now: now))
            #expect(cpPermits(.snooze, observation: observation(phase), now: now))
        }
        #expect(!cpPermits(.snooze, observation: observation("IN_QUEUE", snoozesLeft: 2), now: now))
    }

    @Test("Still and done need a fault phase, a token and a deadline that hasn't passed")
    func stillAndDoneNeedTokenAndLiveDeadline() {
        for action in [CpOwnedAction.still, .done] {
            for phase in ["CHARGING_FAULT", "DIB_PLUG_OUT"] {
                #expect(cpPermits(action, observation: observation(phase, token: "t", deadlineMs: nowMs + 1), now: now))
                #expect(!cpPermits(action, observation: observation(phase, token: "t", deadlineMs: nowMs), now: now))
                #expect(!cpPermits(action, observation: observation(phase, deadlineMs: nowMs + 1), now: now))
                #expect(!cpPermits(action, observation: observation(phase, token: "t"), now: now))
            }
            #expect(!cpPermits(action, observation: observation("ACCEPT_PENDING", token: "t", deadlineMs: nowMs + 1),
                               now: now))
        }
    }

    @Test("Stop needs a session that can be stopped, whatever the queue says")
    func stopNeedsStoppableSession() {
        #expect(cpPermits(.stop, observation: observation("UNKNOWN", sessionID: 42, canStop: true), now: now))
        #expect(!cpPermits(.stop, observation: observation("UNKNOWN", sessionID: 42, canStop: false), now: now))
        #expect(!cpPermits(.stop, observation: observation("UNKNOWN", sessionID: 42), now: now))
        #expect(!cpPermits(.stop, observation: observation("UNKNOWN", canStop: true), now: now))
    }

    @Test("An unknown queue permits nothing but stop, and legacy is never permitted")
    func unknownQueueAndLegacy() {
        for action in CpOwnedAction.allCases where action != .stop {
            #expect(!cpPermits(action, observation: observation("UNKNOWN", token: "t", deadlineMs: nowMs + 1,
                                                                 snoozesLeft: 1), now: now))
        }
        #expect(!cpPermits(.legacy, observation: observation("NOT_QUEUED"), now: now))
    }

    @Test("A parsed read is judged the same way")
    func parsedRead() throws {
        let raw = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"o\"},"
            + "\"stations\":[{\"deviceId\":1}]}}}"
        let parsed = try cpOwnedObservation(statusJson: raw)
        #expect(cpPermits(.accept, observation: parsed, now: now))
        #expect(!cpPermits(.join, observation: parsed, now: now))
    }
}

@Suite("ChargePoint action reply classification")
struct CpActionReplyTests {
    private func body(_ json: String) -> Data { Data(json.utf8) }

    @Test("Accept, snooze and unsnooze are confirmed by a JSON-boolean true result and response.success")
    func booleanAcknowledgementConfirms() {
        for action in [CpOwnedAction.accept, .snooze, .unsnooze] {
            for json in ["{\"result\":true}", "{\"result\":true,\"response\":{\"success\":true}}",
                         "{\"result\":true,\"response\":{}}"] {
                #expect(cpClassifyActionReply(action, status: 200, body: body(json)) == .confirmed)
            }
        }
    }

    @Test("An explicit false result or response.success is a refusal")
    func explicitFalseRefuses() {
        for action in [CpOwnedAction.accept, .snooze, .unsnooze] {
            for json in ["{\"result\":false}", "{\"result\":true,\"response\":{\"success\":false}}",
                         "{\"result\":false,\"response\":{\"success\":true}}"] {
                #expect(cpClassifyActionReply(action, status: 200, body: body(json))
                        == .refused(CP_REFUSED))
            }
        }
    }

    @Test("A malformed acknowledgement is uncertain: it never confirms or refuses")
    func malformedAcknowledgementIsUncertain() {
        let malformed = [
            "{}", "not json", "[true]", "{\"result\":1}", "{\"result\":\"true\"}",
            "{\"result\":true,\"error\":\"x\"}", "{\"result\":true,\"error_message\":\"x\"}",
            "{\"result\":true,\"response\":{\"success\":2}}",
            "{\"result\":true,\"response\":{\"success\":\"false\"}}",
            "{\"result\":true,\"response\":{\"error\":\"refused\",\"success\":true}}",
            "{\"result\":true,\"response\":{\"error_message\":\"refused\"}}",
            "{\"result\":true,\"response\":false}"
        ]
        for json in malformed {
            #expect(cpClassifyActionReply(.accept, status: 200, body: body(json))
                    == .uncertain(CP_ACTION_UNCERTAIN), "\(json)")
        }
        #expect(cpClassifyActionReply(.snooze, status: 200, body: nil)
                == .uncertain(CP_ACTION_UNCERTAIN))
    }

    /// QA-68 on the phone's own path: the brain's F-87 table (`BrainJoinLeaveReplyTests`).
    @Test("A join or leave 2xx is unknown on an HTML page, a challenge or an explicit failure", arguments: [CpOwnedAction.join, .leave])
    func joinLeaveFollowTheBody(_ action: CpOwnedAction) {
        // "" is ChargePoint's real join and leave reply, seen live 2026-12-19.
        for confirmed in ["", "{}", #"{"success":true}"#, #"{"queueId":"q1"}"#, "[]", #"{"error":null}"#, #"{"error":""}"#,
                          #"{"success":true,"error":"x"}"#, #"{"items":[{"success":false}]}"#] {
            #expect(cpClassifyActionReply(action, status: 200, body: body(confirmed)) == .confirmed, "\(confirmed)")
        }
        for unknown in [#"{"url":"https://geo.captcha-delivery.com/captcha/?initialCid=x","datadome":1}"#,
                        #"<html><script src="https://ct.captcha-delivery.com/c.js"></script></html>"#,
                        "<html><body>Service temporarily unavailable</body></html>", "not json", #"{"success":false}"#,
                        #"{"error":"Already on a waitlist"}"#, #"{"error_message":"x"}"#, #"{"response":{"success":false}}"#] {
            #expect(cpClassifyActionReply(action, status: 200, body: body(unknown)) == .uncertain(CP_ACTION_UNCERTAIN), "\(unknown)")
        }
    }

    @Test("Join, leave, still and done are confirmed by an ordinary 2xx")
    func twoHundredConfirmsPlainActions() {
        for action in [CpOwnedAction.join, .leave, .still, .done] {
            #expect(cpClassifyActionReply(action, status: 200, body: body("{}")) == .confirmed)
            #expect(cpClassifyActionReply(action, status: 204, body: nil) == .confirmed)
        }
    }

    @Test("A 401 or 403 reply is a refusal, with the iPhone's wording")
    func authStatusesRefuse() {
        for action in CpOwnedAction.allCases {
            #expect(cpClassifyActionReply(action, status: 403, body: nil) == .refused(CP_REFUSED))
            #expect(cpClassifyActionReply(action, status: 401, body: nil)
                    == .refused("ChargePoint replied 401"))
        }
    }

    @Test("Any other non-2xx reply is uncertain")
    func otherStatusesAreUncertain() {
        for status in [302, 400, 404, 429, 500, 503] {
            #expect(cpClassifyActionReply(.accept, status: status, body: nil)
                    == .uncertain(CP_ACTION_UNCERTAIN))
            #expect(cpClassifyActionReply(.join, status: status, body: body("{\"result\":true}"))
                    == .uncertain(CP_ACTION_UNCERTAIN))
        }
    }

    @Test("No reply after sending is uncertain; no reply because nothing was sent is a refusal")
    func failureWithoutReply() {
        for action in CpOwnedAction.allCases {
            #expect(cpClassifyActionReply(action, status: nil, body: nil)
                    == .uncertain(CP_ACTION_UNCERTAIN))
            #expect(cpClassifyActionReply(action, status: nil, body: nil, delivery: .mayHaveReached)
                    == .uncertain(CP_ACTION_UNCERTAIN))
            #expect(cpClassifyActionReply(action, status: nil, body: nil, delivery: .neverLeft)
                    == .refused(CP_ACTION_NOT_SENT))
        }
    }

    @Test("A reply means the request left: never-left is ignored once a status is known")
    func replyOverridesNeverLeft() {
        #expect(cpClassifyActionReply(.accept, status: 500, body: nil, delivery: .neverLeft)
                == .uncertain(CP_ACTION_UNCERTAIN))
        #expect(cpClassifyActionReply(.join, status: 200, body: nil, delivery: .neverLeft) == .confirmed)
    }

    @Test("Refusal wording is the one HTTP status text the owned transport throws")
    func refusalWordingIsShared() {
        #expect(cpReplyStatusMessage(403) == CP_REFUSED)
        #expect(cpReplyStatusMessage(401) == "ChargePoint replied 401")
        #expect(cpReplyStatusMessage(500) == "ChargePoint replied 500")
        for status in [401, 403] {
            #expect(cpClassifyActionReply(.join, status: status, body: nil) == .refused(cpReplyStatusMessage(status)))
        }
    }
}

/// Whether a read names a waitlist entry an action may target (the iPhone's `selectedQueue`
/// rule, shared with the brain by ruling P5).
@Suite("ChargePoint actionable queue")
struct CpActionableQueueTests {
    private func read(_ json: String) throws -> CpObservation { try cpOwnedObservation(statusJson: json) }

    @Test("The account-wide auto-snooze countdown names no charger: not actionable")
    func accountWideSnoozeCountdown() throws {
        let countdown = try read("""
            {"user_status":{"waitlist":{"state":{"state":"PASS","startTimeUTC":999,"duration":301,"autoSnooze":true},"stations":[]}}}
            """)
        #expect(!cpHasActionableQueue(countdown))
        // The phase rules alone would allow it; the queue rule is what keeps it non-actionable.
        #expect(cpPermits(.unsnooze, observation: countdown, now: Date(timeIntervalSince1970: 0)))
    }

    @Test("An entry with a station, or an offered device, is actionable")
    func entryWithAStationOrDevice() throws {
        #expect(cpHasActionableQueue(try read(
            #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"stations":[{"deviceId":55}]}}}"#)))
        #expect(cpHasActionableQueue(try read(
            #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","deviceId":77,"portNo":1},"stations":[]}}}"#)))
    }

    @Test("Idle is actionable (for join) only when it names no queue")
    func idle() throws {
        #expect(cpHasActionableQueue(try read(#"{"user_status":{}}"#)))
    }
}
