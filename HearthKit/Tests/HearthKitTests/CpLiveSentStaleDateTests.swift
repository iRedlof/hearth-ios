import Foundation
import Testing
import HearthCore
@testable import HearthKit

/// QA-429: Hearth opened after an offer, hold or snooze had run out started its Live Activity with
/// that past deadline as the stale date, and the Lock Screen stayed empty. A stale date that has
/// passed is never sent; one still to come goes out as before.
@Suite struct CpLiveSentStaleDateTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func card(_ phase: CpLivePhase, deadline: TimeInterval?, checked: TimeInterval = 0, updated: TimeInterval? = 0,
                     lapsed: Bool = false) -> CpLiveContent {
        var content = CpLiveContent(phase: phase, word: "Card", deadline: deadline.map { now.addingTimeInterval($0) },
                                    site: "Work", autoOn: false, checkedAt: now.addingTimeInterval(checked),
                                    updatedAt: updated.map { now.addingTimeInterval($0) })
        if lapsed { content.signInLapsed = true }
        return content
    }

    static func sent(_ content: CpLiveContent) -> Date? { content.sentStaleDate(content.activityStaleDate, at: now) }

    @Test(arguments: [CpLivePhase.offer, .held, .snoozed, .done])
    func aCardWhoseTimeRanOutIsNotSentAsStaleAlready(_ phase: CpLivePhase) {
        #expect(Self.sent(Self.card(phase, deadline: -30)) == nil)
        #expect(Self.sent(Self.card(phase, deadline: 0)) == nil, "at its deadline, it has passed")
    }

    @Test(arguments: [CpLivePhase.offer, .held, .snoozed, .done])
    func aDeadlineStillToComeIsSentUnchanged(_ phase: CpLivePhase) {
        #expect(Self.sent(Self.card(phase, deadline: 1)) == Self.now.addingTimeInterval(1))
        #expect(Self.sent(Self.card(phase, deadline: 900)) == Self.now.addingTimeInterval(900))
    }

    @Test func aCardWithNoDeadlineKeepsThirtyMinutesFromTheBrainsTime() {
        #expect(Self.sent(Self.card(.inLine, deadline: nil)) == Self.now.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS))
        #expect(Self.sent(Self.card(.inLine, deadline: nil, updated: nil)) == nil, "phone mode: none, as before")
    }

    /// F-98b's own time (30 min after the last good read) stands while it is to come. The warning and
    /// the "Checked" time are in the content, so a lapse older than that still says so itself.
    @Test func aLapsedSignInKeepsItsOwnTimeUntilItHasPassed() {
        let recent = Self.card(.charging, deadline: nil, checked: -600, lapsed: true)
        #expect(Self.sent(recent) == Self.now.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS - 600))
        let old = Self.card(.charging, deadline: nil, checked: -35 * 60, lapsed: true)
        #expect(Self.sent(old) == nil)
        #expect(old.signInLapsed == true && old.checkedAt == Self.now.addingTimeInterval(-35 * 60))
    }

    /// The Leave question on a card whose time ran out (LA-18-LEAVE): it would go stale as it opens,
    /// and a stale card draws its keys. It runs its own ten seconds instead.
    @Test func aStepOnACardWhoseTimeRanOutRunsUntilItsOwnEnd() {
        let until = Self.now.addingTimeInterval(10)
        let step = CpLiveStep(kind: "leave", token: "t")
        #expect(Self.sent(Self.card(.offer, deadline: -30).showing(step, until: until)) == until)
        #expect(Self.sent(Self.card(.charging, deadline: nil, checked: -35 * 60, lapsed: true).showing(step, until: until)) == until)
        // As before: a deadline during the step ends the step with it.
        #expect(Self.sent(Self.card(.offer, deadline: 4).showing(step, until: until)) == Self.now.addingTimeInterval(4))
        #expect(Self.sent(Self.card(.offer, deadline: 900).showing(step, until: until)) == until)
    }

    /// A step past its own end stays stale, so a confirm step draws the keys and a running one no answer.
    @Test func aStepPastItsOwnEndStaysStale() {
        let ended = Self.now.addingTimeInterval(-1)
        let step = CpLiveStep(kind: "working:perform:leave", token: "t")
        #expect(Self.sent(Self.card(.offer, deadline: -30).showing(step, until: ended)) == ended)
        #expect(Self.sent(Self.card(.offer, deadline: 900).showing(step, until: ended)) == ended)
    }
}
