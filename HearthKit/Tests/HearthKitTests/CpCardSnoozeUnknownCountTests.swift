import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-104 (F-105 Q5): an offer or hold whose snooze count ChargePoint left out draws Snooze as its
/// second key, never Leave, on the widget's card, the Live Activity's card and the island. Only an
/// explicit 0 draws Leave. The card's key rule agrees with HearthCore's (`cpManualKeys`,
/// `CpLiveContent.keys`) and with the admission (`cpPermits`) for every count.
@Suite("QA-104: the card's second key on an unknown snooze count")
struct CpCardSnoozeUnknownCountTests {
    typealias S = CpCardSurfaceParityTests
    static let now = CpCardModelTests.now
    static let phases = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"]
    static let counts: [Int?] = [nil, 0, 1]

    private static func first(_ phase: String) -> String { phase == "ACCEPT_PENDING" ? "accept" : "open" }

    @Test("Unknown count: Snooze is the second key on both cards and the island", arguments: phases)
    func unknownDrawsSnooze(phase: String) throws {
        let s = S.state(phase, snoozes: nil)
        let live = try #require(S.live(s))
        let widget = try #require(S.widget(s))
        #expect(live.keys.map(\.command) == [Self.first(phase), "snooze"])
        #expect(widget.keys.map(\.command) == [Self.first(phase), "snooze"])
        #expect(live.keys.last?.title == "Snooze")
        let content = try #require(cpLiveContent(s, origin: "o", checkedAt: Self.now))
        #expect(cpLiveIslandKeys(content, now: Self.now).keys == CpCardModel.live(content, account: nil, now: Self.now).keys)
    }

    @Test("An explicit 0 still draws Leave", arguments: phases)
    func zeroDrawsLeave(phase: String) throws {
        let s = S.state(phase, snoozes: 0)
        #expect(try #require(S.live(s)).keys.map(\.command) == [Self.first(phase), "leave"])
        #expect(try #require(S.widget(s)).keys.map(\.command) == [Self.first(phase), "leave"])
    }

    @Test("The card, HearthCore's keys and admission agree for every count", arguments: phases, counts)
    func oneRule(phase: String, count: Int?) throws {
        let s = S.state(phase, snoozes: count)
        let card = try #require(S.live(s)).keys.map(\.command)
        let content = try #require(cpLiveContent(s, origin: "o", checkedAt: Self.now))
        #expect(card == cpManualKeys(s).map(\.command))
        #expect(card == content.keys.map(\.command))
        let observation = CpObservation(provider: CpProviderReading(snoozesLeft: count),
            identity: CpObservedIdentity(phase: phase, stationIDs: [1], token: "t", deviceID: 1, port: 1,
                                         startMs: nil, deadlineMs: nil, sessionID: nil))
        #expect(card.contains("snooze") == cpPermits(.snooze, observation: observation, now: Self.now))
    }

    @Test("Auto's failed snooze on an unknown count leads with Snooze now")
    func autoSnoozeFailedUnknown() throws {
        let hold = S.state("PENDING_PLUG_IN", snoozes: nil)
        #expect(try #require(S.live(hold, autoSnoozeFailed: true)).keys.map(\.title) == ["Snooze now", cpOpenAppKeyLabel])
        #expect(try #require(S.widget(hold, autoSnoozeFailed: true)).keys.map(\.title) == ["Snooze now", cpOpenAppKeyLabel])
    }
}
