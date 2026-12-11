import Foundation
import Testing
@testable import BrainCore

// gate.json written by the 0.3 migration (plan Task 1, `Migration03.IpHistory`): a file holding
// only `{"legacy": IpHistory}` is carried over on first boot, then rewritten in the gate's own
// format. The fixtures are the migration's encoder output (`AccountStorage`: sorted keys, dates
// `yyyy-MM-ddTHH:mm:ss+00:00`), for the 0.2.15 fixture's signin.json.

private typealias F = GateFixture

@Suite("GateBook migration seed")
struct GateBookSeedTests {
    /// The 0.2.15 fixture: blocked twice in a row, held 2 h until 14:00Z, sign-ins at 11:00Z and 12:00Z.
    static let seed = #"{"legacy":{"dataDomeBlocks":2,"historyHoldUntil":null,"historyLost":false,"holdLength":7200,"#
        + #""holdUntil":"2026-12-10T14:00:00+00:00","overrideUsed":false,"#
        + #""signInsAt":["2026-12-10T11:00:00+00:00","2026-12-10T12:00:00+00:00"]}}"#
    static let lostSeed = #"{"legacy":{"dataDomeBlocks":0,"historyLost":true,"overrideUsed":false,"signInsAt":[]}}"#
    static let noon = Date(timeIntervalSince1970: 1_796_904_000)  // 2026-12-10T12:00:00Z
    static let holdEnds = Date(timeIntervalSince1970: 1_796_911_200)  // 14:00Z

    private func write(_ text: String) throws -> URL {
        let url = try F.temporaryDirectory().appendingPathComponent(GateBook.fileName)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func seedOnlyGateFileIsCarriedOver() async throws {
        let url = try write(Self.seed)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let now = Self.noon + 1800
        let clock = ManualClock(now)
        let book = try GateBook.load(at: url, now: now)
        let gate = ChargePointGate(policy: .forRole(.production), book: book, clock: clock)
        #expect(await gate.ipHold == IpHold(until: Self.holdEnds, cause: IpHold.dataDome, source: .production))
        #expect(await gate.status.signInsThisHour == 1, "11:00 has left the hour, 12:00 still counts")
        #expect(await admit(gate, F.a, background: true) == Self.holdEnds, "the legacy hold holds background sign-ins")

        // Rewritten at once in the gate's own format, which reads back the same.
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(text.contains(#""version":1"#) && !text.contains("legacy"))
        #expect(try GateBook.load(at: url, now: now) == book)

        // Two legacy blocks in a row: the next block after the hold is the third step.
        clock.set(Self.holdEnds)
        let stub = GateStub()
        stub.answer(.dataDome, for: F.a)
        try await gateCall(gate, stub, F.a, lane: .background)
        #expect(await gate.ipHold?.until == Self.holdEnds + 2400)
    }

    @Test func lostHistoryHoldsEverySignInForAnHour() async throws {
        let url = try write(Self.lostSeed)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let clock = ManualClock(Self.noon)
        let gate = ChargePointGate(policy: .forRole(.production), book: try GateBook.load(at: url, now: Self.noon),
                                   clock: clock)
        #expect(await gate.ipHold == nil, "no DataDome hold is invented")
        #expect(await admit(gate, F.a, background: false, lane: .offerWindow) == Self.noon + 3600,
                "the cap is assumed full: lane 1 cannot skip it")
        clock.set(Self.noon + 3600)
        #expect(await admit(gate, F.a, background: true) == nil)
    }

    @Test func legacyHoldAfterADamagedFileCarries() async throws {
        let url = try write(#"{"legacy":{"dataDomeBlocks":0,"historyHoldUntil":"2026-12-10T04:30:00-08:00","#
            + #""historyLost":false,"holdLength":null,"holdUntil":null,"overrideUsed":false,"signInsAt":[]}}"#)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let clock = ManualClock(Self.noon)
        let gate = ChargePointGate(policy: .forRole(.production), book: try GateBook.load(at: url, now: Self.noon),
                                   clock: clock)
        #expect(await admit(gate, F.a, background: true) == Self.noon + 1800, "a numeric offset is read")
    }

    @Test func legacyKeyBesideTheGatesOwnFormatIsIgnored() throws {
        let dir = try F.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(GateBook.fileName)
        try GateBook.failSafe(url: nil, now: Self.noon).save(to: url)
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let seed = try #require(try JSONSerialization.jsonObject(with: Data(Self.seed.utf8)) as? [String: Any])
        object["legacy"] = seed["legacy"]
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(try GateBook.load(at: url, now: Self.noon) == GateBook.failSafe(url: url, now: Self.noon))
        object["legacy"] = "not a history"
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(try GateBook.load(at: url, now: Self.noon) == GateBook.failSafe(url: url, now: Self.noon))
    }

    @Test func damagedSeedIsRefused() throws {
        let url = try write(#"{"legacy":{"dataDomeBlocks":"two"}}"#)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(throws: GateBookError.self) { try GateBook.load(at: url, now: Self.noon) }
        try Data(#"{"other":1}"#.utf8).write(to: url)
        #expect(throws: GateBookError.self) { try GateBook.load(at: url, now: Self.noon) }
    }
}
