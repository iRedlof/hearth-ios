import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

// The IP's DataDome breaker and the lanes 1–2 tries, as pure values (spec §4): the 10 min hold
// that doubles up to 2 h, the one try per account per hold step, and which replies are blocks.

private typealias F = GateFixture

@Suite("DataDomeBreaker")
struct DataDomeBreakerTests {
    private let ladder = GatePolicy.ladder

    @Test func ladderDoublesToTwoHours() {
        var breaker = DataDomeBreaker()
        var at = F.start
        for length in [600.0, 1200, 2400, 4800, 7200, 7200, 7200] {
            let stepped = breaker.blocked(at: at, ladder: ladder)
            #expect(stepped, "a block after the hold starts the next step")
            #expect(breaker.until == at + length)
            #expect(breaker.holds(at: at + length - 1))
            #expect(!breaker.holds(at: at + length))
            at = at + length
        }
    }

    @Test func blockDuringHoldDoesNotStep() {
        var breaker = DataDomeBreaker()
        let first = breaker.blocked(at: F.start, ladder: ladder)
        let again = breaker.blocked(at: F.start + 100, ladder: ladder)
        #expect(first)
        #expect(!again)
        #expect(breaker.until == F.start + 600)
        #expect(breaker.blocks == 1)
    }

    @Test func clearReplyResetsOnlyOutsideTheHold() {
        var breaker = DataDomeBreaker()
        _ = breaker.blocked(at: F.start, ladder: ladder)
        let clearedInHold = breaker.cleared(at: F.start + 10)
        #expect(!clearedInHold, "a reply in the hold (a try) never ends the hold")
        #expect(breaker.blocks == 1)
        let clearedAfter = breaker.cleared(at: F.start + 600)
        #expect(clearedAfter)
        #expect(breaker.blocks == 0)
        let next = breaker.blocked(at: F.start + 700, ladder: ladder)
        #expect(next)
        #expect(breaker.until == F.start + 1300, "back to the first step")
    }

    @Test func normalizedPullsInAClockThatRanAhead() {
        var breaker = DataDomeBreaker()
        _ = breaker.blocked(at: F.start + 10_000, ladder: ladder)
        breaker.normalize(at: F.start)
        #expect(breaker.until == F.start + 600)
        #expect(breaker.blocks == 1)
    }

    @Test func oneActPerAccountPerStep() {
        var tries = HoldTries()
        let limits = HoldTries.Limits(calls: 8, window: 180)
        let accept = GateAct(kind: .accept)
        let snooze = GateAct(kind: .snooze)
        #expect(!tries.allows(F.a, act: nil, holdStart: F.start, at: F.start + 1, limits: limits), "no act: held")
        #expect(tries.allows(F.a, act: accept, holdStart: F.start, at: F.start + 1, limits: limits))
        tries.use(F.a, act: accept, holdStart: F.start, at: F.start + 1)
        #expect(tries.allows(F.a, act: accept, holdStart: F.start, at: F.start + 180, limits: limits))
        #expect(!tries.allows(F.a, act: accept, holdStart: F.start, at: F.start + 181, limits: limits),
                "180 s from its first call")
        #expect(!tries.allows(F.a, act: snooze, holdStart: F.start, at: F.start + 2, limits: limits), "one act a step")
        #expect(tries.allows(F.b, act: snooze, holdStart: F.start, at: F.start + 2, limits: limits),
                "every account has its own")
        for _ in 2...8 { tries.use(F.a, act: accept, holdStart: F.start, at: F.start + 2) }
        #expect(!tries.allows(F.a, act: accept, holdStart: F.start, at: F.start + 3, limits: limits), "8 calls at most")

        tries.spend(F.b, act: snooze, at: F.start + 5)
        #expect(!tries.allows(F.b, act: snooze, holdStart: F.start, at: F.start + 6, limits: limits),
                "a blocked act is spent")
        #expect(tries.allows(F.a, act: snooze, holdStart: F.start + 600, at: F.start + 601, limits: limits),
                "a new step, a new act")
        tries.forget(F.b)
        #expect(tries.allows(F.b, act: accept, holdStart: F.start, at: F.start + 7, limits: limits))
    }

    @Test func breakerAndTriesRoundTrip() throws {
        var breaker = DataDomeBreaker()
        _ = breaker.blocked(at: F.start, ladder: ladder)
        var tries = HoldTries()
        tries.use(F.a, act: GateAct(kind: .join), holdStart: F.start, at: F.start)
        let state = GateBookState(breaker: breaker, tries: tries)
        let decoded = try JSONDecoder().decode(GateBookState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
    }

    @Test func mergedBreakerKeepsTheLaterHoldAndTheLongerRun() {
        let a = DataDomeBreaker(blocks: 4, until: F.start + 100, length: 4800)
        let b = DataDomeBreaker(blocks: 1, until: F.start + 500, length: 600)
        #expect(DataDomeBreaker.merged(a, b) == DataDomeBreaker(blocks: 4, until: F.start + 500, length: 600))
        #expect(DataDomeBreaker.merged(DataDomeBreaker(), a) == a)
    }

    @Test func whichRepliesAreBlocks() {
        func reply(_ code: Int, body: String = "{}", headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: F.readURL, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
        let read = URLRequest(url: F.readURL)
        let login = URLRequest(url: CpSignIn.loginURL)
        let cookie = ["Set-Cookie": "datadome=x; Domain=.chargepoint.com"]
        let body = StubBodies.dataDomeBlock
        func isBlock(_ request: URLRequest, _ r: (Data, HTTPURLResponse)) -> Bool {
            GateDataDome.isBlock(request: request, data: r.0, response: r.1)
        }
        #expect(isBlock(read, reply(403, body: body)))
        #expect(isBlock(read, reply(403, headers: cookie)), "a read 403 setting the cookie is a block")
        #expect(isBlock(read, reply(403, headers: ["X-DataDome": "protected"])))
        #expect(!isBlock(read, reply(200, headers: cookie)), "ordinary replies set the cookie too")
        #expect(!isBlock(read, reply(429, body: body)), "only a 403 is a block")
        #expect(isBlock(login, reply(403, body: body)))
        #expect(!isBlock(login, reply(403, headers: cookie)), "a wrong password is not a block")
    }
}
