import Foundation
import Testing
@testable import HearthKit

/// QA-399: a card with no place chosen that Hearth Brain sent has the "Checked" time and
/// "Check again"; the phone's own setup card, with nothing to check yet, has neither.
@Suite("The brain's card with no place chosen can be checked again (QA-399)")
struct CpBrainSetupCardCheckTests {
    private typealias F = CpBrainFixture

    /// The brain's cards that say what is to be set up instead of a reading.
    private static let states: [(name: String, state: CpState)] = [
        ("no place", F.state(.notQueued, location: nil)),
        ("signed out, no place", F.state(.notQueued, signedOut: true, location: nil)),
        ("sign in again, no place", F.state(.notQueued, needsReauth: true, location: nil)),
    ]

    private static func withStore(_ body: (CpBrainViewStore) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cp-setup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }   // a left-over temporary folder changes nothing
        try await body(F.viewStore(folder))
    }

    @Test("A read card, and the same card drawn from the kept answer, show the time and the reload")
    func readAndKept() async throws {
        for (name, state) in Self.states {
            try await Self.withStore { store in
                let read = await F.read(try F.body(state), store: store)
                let record = try #require(store.current(scope: F.scope, since: nil))
                for card in [CpBrainCard.actionable(read, scope: F.scope, feedback: nil, now: F.t0),
                             CpBrainCard.actionable(record, feedback: nil, now: F.t0)] {
                    #expect(card.setupSentence != nil, "\(name): still the card that says what to set up")
                    #expect(card.showsFreshness, "\(name)")
                    #expect(!card.checkedAt.isEmpty, "\(name)")
                    #expect(!card.showsFailedCheck, "\(name)")
                    #expect(cpPrimaryKeyRoute(card, origin: card.brainOrigin ?? "", brainMode: true) == .brainPage, "\(name)")
                }
            }
        }
    }

    @Test("After a failed read it says Refresh to retry, and has the reload for it", arguments: [
        (HaError(HaBrainText.unreachable, code: 503), CpBrainText.unreachableLine),
        (HaError(HaBrainText.notAllowed, code: 403), CpBrainText.notAllowedLine),
    ])
    func failedRead(error: HaError, line: String) async throws {
        for (name, state) in Self.states {
            try await Self.withStore { store in
                _ = await F.read(try F.body(state), store: store)
                let failed = await F.failing(error, store: store, at: F.t0.addingTimeInterval(60))
                let card = CpBrainCard.actionable(failed, scope: F.scope, feedback: nil, now: F.t0.addingTimeInterval(60))
                #expect(card.sub == line, "\(name)")
                #expect(card.showsFreshness, "\(name)")
                #expect(!card.checkedAt.isEmpty, "\(name)")
                #expect(card.showsFailedCheck, "\(name)")
                #expect(cpPrimaryKeyRoute(card, origin: card.brainOrigin ?? "", brainMode: true) == .brainPage, "\(name)")
            }
        }
    }

    @Test("The phone's own setup card shows neither, old or not")
    func phoneSetupCard() {
        for (name, state) in Self.states {
            var card = F.iPhoneDisplay(state)
            for stale in [false, true] {
                card.stale = stale
                #expect(card.setupSentence != nil && !card.showsFreshness, "\(name), stale \(stale)")
                #expect(!card.showsFailedCheck, "\(name), stale \(stale)")
            }
        }
    }

    @Test("A card with a place, the brain's notices and the Checking card are as before")
    func othersUnchanged() async throws {
        let signedOut = F.state(.notQueued, signedOut: true)
        var phone = F.iPhoneDisplay(signedOut)
        #expect(phone.showsFreshness && !phone.showsFailedCheck)
        phone.stale = true
        #expect(phone.showsFreshness && phone.showsFailedCheck)
        let brain = CpBrainCard.actionable(await F.read(try F.body(signedOut), store: nil), scope: F.scope, feedback: nil, now: F.t0)
        #expect(brain.showsFreshness && !brain.showsFailedCheck)
        for notice in [CpBrainNotice.unreachable(from: nil, checkedAt: F.t0), CpBrainNotice.notReadYet(from: nil, checkedAt: F.t0),
                       CpBrainNotice.haSignIn(from: nil, checkedAt: F.t0), CpBrainNotice.updateBrain(from: nil, checkedAt: F.t0)] {
            #expect(notice.showsFreshness && !notice.showsFailedCheck, "\(notice.setupSentence ?? "")")
        }
        #expect(!CpHomeCheck.card.showsFreshness && !CpHomeCheck.card.showsFailedCheck)
    }

    @Test("Only the brain's setup card may give up the time, then the reload, and the header it had before comes last")
    func headerForms() async throws {
        for (name, state) in Self.states {
            let brain = CpBrainCard.actionable(await F.read(try F.body(state), store: nil), scope: F.scope, feedback: nil, now: F.t0)
            #expect(brain.headerForms == [.full, .reload, .bare], "\(name)")
            #expect(F.iPhoneDisplay(state).headerForms == [.full], "\(name)")
        }
        let placed = CpBrainCard.actionable(await F.read(try F.body(F.state(.notQueued)), store: nil), scope: F.scope, feedback: nil, now: F.t0)
        #expect(placed.brainOrigin != nil && placed.headerForms == [.full])
        #expect(CpBrainNotice.unreachable(from: nil, checkedAt: F.t0).headerForms == [.full])
    }

    /// The drawn sizes are measured in the real view: `CpFitAuditTests.testTheBrainsSetupCardNeverLosesItsKeyToTheHeader`.
    @Test("The card's header asks both, and gives way in that order")
    func headerSource() throws {
        let view = try WidgetNoOpenSourceTests.source("Shared/CpBeaconView.swift")
        #expect(view.contains("shown: snap.showsFreshness && header != .bare,\n                           checkFailed: snap.showsFailedCheck)"))
        #expect(view.contains("checked: header == .full ? panelCheckedTime(snap.checkedAt) : nil"))
        #expect(view.contains("ForEach(bodyChoices(fit), id: \\.self)"))
        #expect(view.contains("return headers.map { BodyChoice(floorRows: 1, header: $0) }"))
    }
}
