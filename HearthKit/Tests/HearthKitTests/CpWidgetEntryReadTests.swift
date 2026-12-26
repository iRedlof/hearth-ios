import Foundation
import Testing
import XCTest
@testable import HearthCore
@testable import HearthKit

/// QA-73 PR 5 review (#278, Important 1): a widget entry's snapshot and the stage its card is drawn
/// from come from ONE read, so a write landing between the fetch and the stage can never pair one
/// answer's snapshot (its keys' origin) with another answer's state (keys the brain or the runtime
/// would refuse, F-99a / F-101). Brain mode: the fetch's own read (its answer, or the kept one it
/// drew after a failure); phone mode: one read of the store, the snapshot and the stage both.
final class CpWidgetEntryReadTests: XCTestCase {
    typealias F = CpBrainFixture

    /// The store's unavailable card (`CpSessionStore.unavailableSnapshot`'s kind: a notice).
    static let unavailable = CpBrainNotice.notReadYet(from: nil, checkedAt: F.t0)

    static let inLine = F.state(.inLine(place: 3, state: "WAITING", stations: 4, offer: nil, auto: true), autoOn: true)
    static let charging = F.state(.notQueued, charging: CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2,
                                                                   minutes: 65, canStop: true))

    // MARK: Brain mode

    func testABrainEntryTakesTheReadsOwnAnswerNotAWriteThatLandsAfterIt() async throws {
        let store = F.viewStore(F.directory(self))
        let read = await F.read(try F.body(Self.inLine), store: store)
        // The injected write: a newer answer (charging) lands between the fetch and the entry.
        _ = try store.apply(F.record(Self.charging, brainNow: F.t0.addingTimeInterval(60)), since: nil,
                            deviceNow: F.t0.addingTimeInterval(60))
        XCTAssertEqual(store.current(scope: F.scope, since: nil)?.state, Self.charging, "the write landed")

        let snap = CpBrainCard.actionable(read, scope: F.scope, feedback: nil, now: F.t0)
        let entry = CpWidgetEntryRead.entry(snapshot: snap, storeFailed: false, brain: read, now: F.t0, unavailable: Self.unavailable,
                                            readStore: { XCTFail("brain mode never reads the phone's store"); throw CpTestStop() },
                                            keyOrigin: { $0.brainOrigin ?? "" })
        XCTAssertEqual(entry.snap, snap)
        XCTAssertFalse(entry.fellBack)
        XCTAssertEqual(entry.stage?.state, Self.inLine, "the read's own state, never the later write's")
        XCTAssertEqual(entry.stage?.keyOrigin, snap.brainOrigin, "the keys carry the snapshot's own origin")
        let card = try XCTUnwrap(CpCardModel.widget(entry.snap, stage: entry.stage, now: F.t0))
        XCTAssertEqual(card.keys.map(\.title), ["Leave"], "in line keys over the in-line snapshot")
    }

    /// QA-416: a fetched card's stage says what its read was drawn with.
    func testABrainEntrysStageCarriesNoAnswer() async throws {
        var read = await F.read(try F.body(Self.inLine), store: F.viewStore(F.directory(self)))
        for unanswered in [false, true] {
            read.unanswered = unanswered
            let entry = CpWidgetEntryRead.entry(snapshot: read.display, storeFailed: false, brain: read, now: F.t0,
                                                unavailable: Self.unavailable, readStore: { throw CpTestStop() }, keyOrigin: { _ in "o" })
            XCTAssertEqual(entry.stage?.unanswered, unanswered)
        }
    }

    func testAFailedBrainReadDrawsTheAnswerItKeptWithThatAnswersFacts() async throws {
        let store = F.viewStore(F.directory(self))
        _ = await F.read(try F.body(Self.charging), store: store)
        // No answer: the last real card, with the failed-check look (`CpBrainNotice.unreachable`).
        let read = await F.failing(CpTestStop(), store: store, at: F.t0.addingTimeInterval(30))
        XCTAssertNotNil(read.failure)
        let snap = CpBrainCard.actionable(read, scope: F.scope, feedback: nil, now: F.t0.addingTimeInterval(30))
        let entry = CpWidgetEntryRead.entry(snapshot: snap, storeFailed: false, brain: read, now: F.t0, unavailable: Self.unavailable,
                                            readStore: { throw CpTestStop() }, keyOrigin: { $0.brainOrigin ?? "" })
        XCTAssertEqual(entry.stage?.state, read.state)
        XCTAssertEqual(entry.stage?.state, Self.charging)
        XCTAssertEqual(read.record?.state, read.state, "the read carries the answer it drew")
    }

    // MARK: Phone mode

    func testAPhoneEntryTakesTheSnapshotAndTheStageFromOneStoreRead() throws {
        let before = Self.stored(Self.inLine), after = Self.stored(Self.charging)
        let fetched = try before.displaySnapshot(now: F.t0)
        // The injected write: the store holds the charging reading by the time the entry reads it.
        var reads = 0
        let entry = CpWidgetEntryRead.entry(snapshot: fetched, storeFailed: false, brain: nil, now: F.t0, unavailable: Self.unavailable,
                                            readStore: { reads += 1; return after }, keyOrigin: { _ in "o" })
        XCTAssertEqual(reads, 1, "one read")
        XCTAssertFalse(entry.fellBack)
        XCTAssertEqual(entry.snap, try after.displaySnapshot(now: F.t0), "the read's snapshot, not the fetch's older one")
        XCTAssertEqual(entry.stage?.state, try after.viewState)
        let card = try XCTUnwrap(CpCardModel.widget(entry.snap, stage: entry.stage, now: F.t0))
        XCTAssertEqual(card.keys.map(\.title), ["Stop"], "charging keys over the charging snapshot")
    }

    /// #278 review (minor): a ChargePoint-side failed check on the phone's own path (the store keeps
    /// the last reading and the failure, `displaySnapshot`) still draws the one card with the amber dot.
    func testAPhoneFailedCheckDrawsTheCardWithTheFailedCheckDot() throws {
        let stored = Self.stored(Self.inLine, failure: CpStateFailure(message: "No connection", attemptedAt: F.t0,
                                                                      kind: .network))
        let entry = CpWidgetEntryRead.entry(snapshot: try stored.displaySnapshot(now: F.t0), storeFailed: false, brain: nil,
                                            now: F.t0, unavailable: Self.unavailable, readStore: { stored },
                                            keyOrigin: { _ in "o" })
        XCTAssertTrue(entry.snap.stale, "kept data after a failed check")
        let card = try XCTUnwrap(CpCardModel.widget(entry.snap, stage: entry.stage, now: F.t0))
        XCTAssertTrue(card.freshness.showsCheckFailed, "the amber dot on the ↻")
        XCTAssertEqual(card.keys.map(\.title), ["Leave"], "the kept in-line card, its keys live")
    }

    func testAStoreThatCouldNotBeReadDrawsTheUnavailableCardWithNoStage() {
        let unavailable = F.iPhoneDisplay(Self.inLine)
        let failed = CpWidgetEntryRead.entry(snapshot: unavailable, storeFailed: true, brain: nil, now: F.t0, unavailable: Self.unavailable,
                                             readStore: { XCTFail("not read again"); throw CpTestStop() },
                                             keyOrigin: { _ in "o" })
        XCTAssertEqual(failed.snap, unavailable)
        XCTAssertNil(failed.stage)
        XCTAssertFalse(failed.fellBack, "the fetch's own failure, already reported by it")
        let unreadable = CpWidgetEntryRead.entry(snapshot: unavailable, storeFailed: false, brain: nil, now: F.t0, unavailable: Self.unavailable,
                                                 readStore: { throw CpTestStop() }, keyOrigin: { _ in "o" })
        XCTAssertEqual(unreadable.snap, Self.unavailable, "a read that fails draws the unavailable card, never a run card with no stage")
        XCTAssertNil(unreadable.stage)
        // #282 review: the fall back is reported, so the widget reads again at the failure pace
        // and its diagnostics log a failed read, not a good one.
        XCTAssertTrue(unreadable.fellBack, "the entry's own read failed: reported as unread")
    }

    /// The phone's own stored state for a signed-in account that read `state`.
    static func stored(_ state: CpState, failure: CpStateFailure? = nil) -> CpStoreSnapshot {
        let stamp = CpContextStamp(accountGeneration: "a", selectionRevision: "s", runID: "r", modeRevision: "m",
                                   settingsRevision: "x")
        let provider = CpProviderReading(waitlist: state.waitlist, charging: state.charging, availability: state.now,
                                         floors: state.floors, snoozesLeft: state.snoozesLeft)
        return CpStoreSnapshot(session: CpSession(token: "inert-cookie", userId: 17, email: "driver@example.invalid",
                                                  renewedAt: 900_000),
                               location: state.location, run: CpRun(armed: state.autoOn),
                               alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: true, second: true),
                               udid: "inert-device", context: stamp,
                               reading: CpStoredReading(provider: provider, observedAt: F.t0),
                               failure: failure, activeRead: nil)
    }
}

struct CpTestStop: Error {}

/// #278 review (Important 2): a notice or setup card (`setupSentence`, by presence) is never
/// drawn as a run card, whatever state the read kept: e.g. Home Assistant's sign-in lapsed while
/// in line draws the notice, not the kept In line card with its Leave key.
@Suite("ChargePoint unified card: notices draw as notices")
struct CpCardWidgetNoticeTests {
    static let now = CpCardModelTests.now

    @Test("A brain notice while in line: no card (the notice is drawn), no Leave key")
    func noticeWhileInLine() {
        let s = CpCardSurfaceParityTests.state("WAITING")
        let last = CpCardWidgetEntryTests.snap(s)
        let notice = CpBrainNotice.haSignIn(from: last, checkedAt: Self.now)
        let stage = CpCardWidgetEntryTests.stage(s)
        #expect(CpCardModel.widget(notice, stage: stage, now: Self.now) == nil)
        #expect(!notice.keys.contains { $0.command == "leave" })
        #expect(CpCardModel.widget(last, stage: stage, now: Self.now)?.keys.map(\.title) == ["Leave"], "the run card itself")
    }

    @Test("Every brain notice, and the phone's setup card, draws as itself")
    func everyNotice() {
        let s = CpCardSurfaceParityTests.state("ACCEPT_PENDING")
        let last = CpCardWidgetEntryTests.snap(s)
        var setup = last
        setup.setupSentence = "Choose a site"
        let notices = [CpBrainNotice.notReadYet(from: last, checkedAt: Self.now),
                       CpBrainNotice.updateHearth(from: last, checkedAt: Self.now),
                       CpBrainNotice.updateBrain(from: last, checkedAt: Self.now),
                       CpBrainNotice.notLinked(from: last, checkedAt: Self.now),
                       CpBrainNotice.haSignIn(from: last, checkedAt: Self.now), setup]
        for notice in notices {
            #expect(CpCardModel.widget(notice, stage: CpCardWidgetEntryTests.stage(s), now: Self.now) == nil)
        }
    }

    @Test("Unreachable with a last real card keeps that card, with the failed-check dot (Android's)")
    func unreachableKeepsTheCard() throws {
        let s = CpCardSurfaceParityTests.state("WAITING")
        let kept = CpBrainNotice.unreachable(from: CpCardWidgetEntryTests.snap(s), checkedAt: Self.now)
        let card = try #require(CpCardModel.widget(kept, stage: CpCardWidgetEntryTests.stage(s), now: Self.now))
        #expect(card.freshness.showsCheckFailed)
    }
}

/// #278 review (minor): phone mode's keys route as `CpBeaconView` routes them (`cpKeyRoute`): the
/// confirmed ones open their step (`CpConfirmOpenIntent`), Keep charging and I'm done run at once
/// (`CpCommandIntent`), Open app opens ChargePoint; a step's choice answers on the phone
/// (`CpConfirmAnswerIntent(.widget)`), in brain mode through the brain (`CpConfirmWidgetAnswerIntent`).
@Suite("ChargePoint unified card: the widget's key routes")
struct CpCardWidgetRouteTests {
    static let now = CpCardModelTests.now

    static func phone(_ s: CpState) -> CpWidgetCardStage {
        CpWidgetCardStage(state: s, sessionKw: nil, autoSnoozeFailed: false, signInLapsed: false, keyOrigin: "o",
                          brainMode: false)
    }

    static func routes(_ s: CpState) -> [String: CpCardKeyAction] {
        let card = CpCardModel.widget(CpCardWidgetEntryTests.snap(s), stage: phone(s), now: now)
        return Dictionary(uniqueKeysWithValues: (card?.keys ?? []).map { ($0.command, $0.action) })
    }

    static func confirm(_ kind: CpConfirmKind) -> CpCardKeyAction {
        .widgetRoute(.confirm(CpConfirmRequest(kind: kind, origin: "o", autoMode: nil)!), origin: "o")
    }

    @Test("Accept, Snooze, Leave, Rejoin, Stop and I'm done open their step; Keep charging runs; Open app opens ChargePoint")
    func everyKey() {
        let P = CpCardSurfaceParityTests.self
        #expect(Self.routes(P.state("ACCEPT_PENDING")) == ["accept": Self.confirm(.accept), "snooze": Self.confirm(.snooze)])
        #expect(Self.routes(P.state("WAITING")) == ["leave": Self.confirm(.leave)])
        #expect(Self.routes(P.state("PASS")) == ["unsnooze": Self.confirm(.unsnooze), "leave": Self.confirm(.leave)])
        #expect(Self.routes(P.state("CHARGING", charging: P.session)) == ["stop": Self.confirm(.stop)])
        #expect(Self.routes(P.state("CHARGING_FAULT")) == ["still": .widgetRoute(.command("still"), origin: "o"),
                                                           "done": Self.confirm(.done)])
        #expect(Self.routes(P.state("PENDING_PLUG_IN"))["open"] == .widgetRoute(.openApp, origin: "o"))
        #expect(Self.routes(P.state("PENDING_PLUG_OUT")) == ["open": .widgetRoute(.openApp, origin: "o")])
    }

    @Test("A step's choice answers on the phone in phone mode, through the brain in brain mode")
    func stepAnswers() throws {
        let s = CpCardSurfaceParityTests.state("ACCEPT_PENDING")
        let snap = CpCardWidgetEntryTests.snap(s)
        let request = try #require(CpConfirmRequest(kind: .accept, origin: "o", autoMode: nil))
        let context = CpConfirmContext(site: "Harbor Garage", address: "", chargers: 2, snoozesLeft: 1, autoArmed: true,
                                       charger: snap.goTo, siteChargers: 2)
        let step = cpOpenPendingConfirm(request, surface: .widget, context: context, token: "t", now: Self.now)
        for brain in [false, true] {
            var stage = Self.phone(s)
            stage.brainMode = brain
            let card = try #require(CpCardModel.widget(snap, stage: stage, confirm: step, now: Self.now))
            let choices = card.keys.filter { if case .widgetAnswer = $0.action { return true }; return false }
            #expect(!choices.isEmpty)
            for key in choices {
                guard case .widgetAnswer(let token, _, let viaBrain) = key.action else { continue }
                #expect(token == "t" && viaBrain == brain)
            }
            #expect(card.keys.contains { $0.action == .widgetCancel(token: "t") }, "Not yet cancels the step")
        }
    }
}
