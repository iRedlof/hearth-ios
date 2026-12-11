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

    @Test func oneTryPerAccountPerStep() {
        var tries = HoldTries()
        let window = GatePolicy.forRole(.production).holdTryWindow
        #expect(tries.allows(F.a, holdStart: F.start, at: F.start + 1, window: window))
        let opened = tries.use(F.a, holdStart: F.start, at: F.start + 1, window: window)
        let reopened = tries.use(F.a, holdStart: F.start, at: F.start + 30, window: window)
        #expect(opened, "the try opens")
        #expect(!reopened, "the same try")
        #expect(tries.allows(F.a, holdStart: F.start, at: F.start + 60, window: window))
        #expect(!tries.allows(F.a, holdStart: F.start, at: F.start + 61, window: window), "the window is over")
        #expect(tries.allows(F.b, holdStart: F.start, at: F.start + 61, window: window), "every account has its own")

        tries.spend(F.b, at: F.start + 62)
        #expect(!tries.allows(F.b, holdStart: F.start, at: F.start + 63, window: window), "a blocked try is spent")
        #expect(tries.allows(F.a, holdStart: F.start + 600, at: F.start + 601, window: window), "a new step, a new try")
        #expect(tries.allows(F.b, holdStart: F.start + 600, at: F.start + 601, window: window))
    }

    @Test func breakerAndTriesRoundTrip() throws {
        var breaker = DataDomeBreaker()
        _ = breaker.blocked(at: F.start, ladder: ladder)
        var tries = HoldTries()
        _ = tries.use(F.a, holdStart: F.start, at: F.start, window: 60)
        let state = GateBookState(breaker: breaker, tries: tries)
        let decoded = try JSONDecoder().decode(GateBookState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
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
