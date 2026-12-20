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

    @Test("F-101a: the island draws keys only in the timed and ask stages, as approved")
    func whereKeysShow() throws {
        func draws(_ s: CpState) throws -> Bool { cpLiveIslandDrawsKeys(try #require(Self.content(s))) }
        #expect(try !draws(S.state("WAITING")), "in line: the tracker and the lead, no Leave")
        #expect(try !draws(S.state("CHARGING", charging: S.session)), "charging: the tracker and its facts, no Stop")
        #expect(try draws(S.state("ACCEPT_PENDING")))
        #expect(try draws(S.state("PENDING_PLUG_IN")))
        #expect(try draws(S.state("OVER_STAYED", until: -60)))
        let offer = try #require(Self.content(S.state("ACCEPT_PENDING")))
        let asked = cpLiveStepContent(shown: offer, stored: nil, step: CpLiveStep(kind: "snooze", token: "t"),
                                      origin: "origin-x", until: Self.now.addingTimeInterval(20))
        #expect(asked.pendingStep != nil && cpLiveIslandDrawsKeys(asked), "an ask shows its keys")
    }

    @Test("The ask's Tap again and a failed step's reason, on the island")
    func stepCaptions() throws {
        let shown = try #require(Self.content(S.state("ACCEPT_PENDING")))
        let asked = cpLiveStepContent(shown: shown, stored: nil, step: CpLiveStep(kind: "accept", token: "t"),
                                      origin: "origin-x", until: Self.now.addingTimeInterval(20))
        let early = try #require(cpLiveEarlyTapContent(shown: asked, token: "t"))
        #expect(cpLiveIslandCaption(early) == cpConfirmTapAgainTitle)
        #expect(cpLiveIslandKeys(early, now: Self.now).keys == CpCardModel.live(early, account: nil, now: Self.now).keys)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "origin-x",
                                                        token: "t", until: Self.now.addingTimeInterval(20)))
        let failed = try #require(cpLiveFailedContent(shown: working, answer: "perform:accept", token: "t",
                                                      until: Self.now.addingTimeInterval(20)))
        #expect(cpLiveIslandFailure(failed) == cpLiveFailedButtons(failed)?.title)
        #expect(cpLiveIslandKeys(failed, now: Self.now).keys == CpCardModel.live(failed, account: nil, now: Self.now).keys)
        var unanswered = working
        unanswered.pendingStep = cpLiveNoAnswerStep(try #require(working.pendingStep))
        #expect(cpLiveIslandFailure(unanswered) == cpLiveNoAnswerTitle)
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
