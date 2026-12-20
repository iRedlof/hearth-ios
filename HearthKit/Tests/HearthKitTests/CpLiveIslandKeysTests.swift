import Foundation
import Testing
@testable import HearthKit

/// QA-73 / F-101: the island's keys are the card's (one key rule): the same words and the same
/// routes, from `cpCardCommands` and `liveAction`, never the content's own `keys`.
@Suite("ChargePoint island: the card's keys")
struct CpLiveIslandKeysTests {
    typealias S = CpCardSurfaceParityTests
    static let now = CpCardModelTests.now

    static func content(_ s: CpState, autoSnoozeFailed: Bool = false) -> CpLiveContent? {
        cpLiveContent(s, origin: "origin-x", checkedAt: now, autoSnoozeFailed: autoSnoozeFailed)
    }

    static let states: [(String, CpState, Bool)] = [
        ("offer", S.state("ACCEPT_PENDING"), false),
        ("offer, no snoozes", S.state("ACCEPT_PENDING", snoozes: 0), false),
        ("offer, deadline unknown", S.state("ACCEPT_PENDING", unknownDeadline: true), false),
        ("offer, time ran out", S.state("ACCEPT_PENDING", until: -30), false),
        ("hold", S.state("PENDING_PLUG_IN"), false),
        ("hold, Auto's snooze failed", S.state("PENDING_PLUG_IN"), true),
        ("snoozed", S.state("PASS"), false),
        ("not charging", S.state("CHARGING_FAULT"), false),
        ("unplugged", S.state("DIB_PLUG_OUT"), false),
        ("charging", S.state("CHARGING", charging: S.session), false),
        ("charging, can't stop", S.state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2,
                                                                         minutes: 65, canStop: false)), false),
        ("charging, sign-in lapsed", S.state("CHARGING", charging: S.session, signedOut: true), false),
        ("in line", S.state("WAITING"), false),
        ("complete", S.state("PENDING_PLUG_OUT"), false),
        ("overdue", S.state("OVER_STAYED", until: -60), false),
    ]

    @Test("Every state: the island's keys and routes are the card's", arguments: states.indices)
    func islandKeysAreTheCards(index: Int) throws {
        let (name, state, failed) = Self.states[index]
        let c = try #require(Self.content(state, autoSnoozeFailed: failed), "\(name)")
        let card = CpCardModel.live(c, account: nil, now: Self.now)
        let island = cpLiveIslandKeys(c, now: Self.now)
        #expect(island.keys == card.keys, "\(name)")
        #expect(island.working == card.working?.title, "\(name)")
    }

    @Test("The rules the island used to miss")
    func theRulesItMissed() throws {
        func titles(_ s: CpState, _ failed: Bool = false) throws -> [String] {
            let c = try #require(Self.content(s, autoSnoozeFailed: failed))
            return cpLiveIslandKeys(c, now: Self.now).keys.map { $0.title }
        }
        #expect(try titles(S.state("CHARGING_FAULT")) == ["Keep charging", "I'm done"])
        #expect(try titles(S.state("ACCEPT_PENDING", unknownDeadline: true)) == ["Check again", "Leave"])
        #expect(try titles(S.state("PENDING_PLUG_IN"), true).first == "Snooze now")
        #expect(try titles(S.state("CHARGING", charging: S.session, signedOut: true)) == ["Sign in", cpOpenAppKeyLabel])
    }

    @Test("No origin: no key sends anything (an empty origin never reaches an intent)")
    func noOriginIsInert() throws {
        var c = try #require(Self.content(S.state("ACCEPT_PENDING")))
        c.origin = ""
        let actions: [CpCardKeyAction] = cpLiveIslandKeys(c, now: Self.now).keys.map { $0.action }
        let inert: [CpCardKeyAction] = [.inert, .openApp, .check]
        #expect(actions.allSatisfy { inert.contains($0) }, "\(actions)")
    }

    @Test("Past its move-by, the island says Now, as the card does (F-86b)")
    func pastMoveBy() throws {
        let overdue = try #require(Self.content(S.state("OVER_STAYED", until: -60)))
        let complete = try #require(Self.content(S.state("PENDING_PLUG_OUT", until: -60)))
        let early = try #require(Self.content(S.state("PENDING_PLUG_OUT", until: 600)))
        #expect(cpCardPastMoveBy(overdue, now: Self.now))
        #expect(cpCardPastMoveBy(complete, now: Self.now))
        #expect(!cpCardPastMoveBy(early, now: Self.now))
    }
}
