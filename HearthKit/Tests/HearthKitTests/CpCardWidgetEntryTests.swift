import Foundation
import Testing
@testable import HearthKit

/// QA-73 PR 5: the medium widget draws the one card from what its timeline entry carries
/// (`CpWidgetCardStage`: the state the snapshot was drawn from and the brain's or store's facts
/// beside it, read when the entry is made, never while it draws), and its header keeps the old
/// header's freshness states: "Checking" with the ↻ dimmed while a command of the card's own runs,
/// the amber dot when the last check failed (`BeaconPanelHeader.freshness`).
@Suite("ChargePoint unified card: the widget's entry")
struct CpCardWidgetEntryTests {
    static let now = CpCardModelTests.now
    static let session = CpCardModelTests.session

    static func snap(_ s: CpState) -> CpSnapshot { cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: now) }

    static func stage(_ s: CpState, sessionKw: Double? = nil, autoSnoozeFailed: Bool = false,
                      signInLapsed: Bool = false) -> CpWidgetCardStage {
        CpWidgetCardStage(state: s, sessionKw: sessionKw, autoSnoozeFailed: autoSnoozeFailed, signInLapsed: signInLapsed,
                          keyOrigin: "o", brainMode: true)
    }

    // MARK: The entry carries the stage

    @Test("The card from the entry's stage is the card from the same inputs")
    func stageIsTheInputs() {
        let s = CpCardSurfaceParityTests.state("ACCEPT_PENDING")
        let fromStage = CpCardModel.widget(Self.snap(s), stage: Self.stage(s, autoSnoozeFailed: true), now: Self.now)
        let fromInputs = CpCardModel.widget(Self.snap(s), state: s, sessionKw: nil, autoSnoozeFailed: true,
                                            keyOrigin: "o", brainMode: true, now: Self.now)
        #expect(fromStage == fromInputs)
        #expect(fromStage?.keys.map(\.title) == ["Snooze now", "Accept now"])
    }

    @Test("No state in the entry (idle, signed out, unread): no card, the Beacon card draws it")
    func noStateNoCard() {
        let s = CpCardSurfaceParityTests.state("ACCEPT_PENDING")
        let stage = CpWidgetCardStage(state: nil, sessionKw: nil, autoSnoozeFailed: false, signInLapsed: false,
                                      keyOrigin: "", brainMode: false)
        #expect(CpCardModel.widget(Self.snap(s), stage: stage, now: Self.now) == nil)
        #expect(CpCardModel.widget(Self.snap(s), stage: nil, now: Self.now) == nil)
    }

    @Test("The brain's lapsed sign-in (signed in again, no good reading yet): Sign in and Open app, as the Live Activity")
    func brainLapseReachesTheWidget() throws {
        let s = CpCardSurfaceParityTests.state("CHARGING", charging: Self.session)
        let widget = try #require(CpCardModel.widget(Self.snap(s), stage: Self.stage(s, signInLapsed: true), now: Self.now))
        let content = try #require(cpLiveContent(s, origin: "fixture", checkedAt: Self.now, signInLapsed: true))
        let live = CpCardModel.live(content, account: "alex", now: Self.now)
        #expect(widget.keys.map(\.title) == ["Sign in", cpOpenAppKeyLabel])
        #expect(CpCardSurfaceParityTests.Face(widget) == CpCardSurfaceParityTests.Face(live))
        #expect(widget.tracker == CpTrackerState(current: .charging, marker: .warning))
    }

    @Test("The brain's session power reaches the widget's rail, as the Live Activity's")
    func brainSessionKw() throws {
        let s = CpCardSurfaceParityTests.state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: nil, energyKwh: 3.2,
                                                                                 minutes: 65, canStop: true))
        let widget = try #require(CpCardModel.widget(Self.snap(s), stage: Self.stage(s, sessionKw: 7.2), now: Self.now))
        #expect(widget.rail.sessionKw == 7.2)
    }

    /// QA-416: the line is on the drawn card, on one without a clock too (its snapshot's line is `sub`, which this card
    /// doesn't draw), and on an excluded offer beside its warning. The keys stay.
    @Test("After no answer every run card says so", arguments: [("CHARGING", "stop"), ("WAITING", "leave"), ("ACCEPT_PENDING", "snooze"), ("excluded", "leave")])
    func unansweredIsDrawn(status: String, command: String) throws {
        let excluded = status == "excluded"
        let s = CpCardSurfaceParityTests.state(excluded ? "ACCEPT_PENDING" : status, charging: status == "CHARGING" ? Self.session : nil)
        var snap = Self.snap(s)
        if excluded { snap.offerExcluded = true }
        #expect((snap.deadline == nil) == (command == "stop" || status == "WAITING"), "which cards have a clock")
        for failure in [CpBrainCommandText.timeout, CP_ACTION_UNCERTAIN] {
            let record = CpBrainCommandFeedback(scope: "s", command: command, requestId: "r", startedAt: Self.now, endedAt: Self.now,
                                                failure: failure, done: false)
            let plain = try #require(CpCardModel.widget(snap, stage: Self.stage(s), now: Self.now))
            let card = try #require(CpCardModel.widget(record.applied(to: snap, now: Self.now), stage: Self.stage(s), now: Self.now))
            #expect(card.caption == CpCardCaption(text: cpCardNoAnswerCaption, warn: true), "\(status)")
            #expect(card.keys.map(\.title) == plain.keys.map(\.title) && card.working == nil && card.body.warning == plain.body.warning)
        }
    }

    /// The card asks the snapshot's flag, never its words: other words with the flag say it, the same words without it don't.
    @Test("No answer is told by its flag, not by its words")
    func unansweredIsAFlag() throws {
        let s = CpCardSurfaceParityTests.state("CHARGING", charging: Self.session)
        var flagged = Self.snap(s), worded = Self.snap(s)
        flagged.unanswered = true
        worded.sub = cpCardNoAnswerCaption
        let says = try #require(CpCardModel.widget(flagged, stage: Self.stage(s), now: Self.now))
        let silent = try #require(CpCardModel.widget(worded, stage: Self.stage(s), now: Self.now))
        let usual = try #require(CpCardModel.widget(Self.snap(s), stage: Self.stage(s), now: Self.now))
        #expect(says.caption == CpCardCaption(text: cpCardNoAnswerCaption, warn: true))
        #expect(silent.caption == usual.caption && usual.caption != says.caption)
        // Never on the wire unless it is so, and a card kept by an older Hearth still reads.
        let plain = try JSONEncoder().encode(Self.snap(s))
        #expect(!String(decoding: plain, as: UTF8.self).contains("unanswered"))
        #expect(try JSONDecoder().decode(CpSnapshot.self, from: plain).unanswered == nil)
    }

    // MARK: The header's freshness (BeaconPanelHeader's states)

    @Test("A settled card: Checked, no dot")
    func settled() throws {
        let s = CpCardSurfaceParityTests.state("WAITING")
        let card = try #require(CpCardModel.widget(Self.snap(s), stage: Self.stage(s), now: Self.now))
        #expect(card.freshness == .settled)
        #expect(card.stampWord == "Checked")
        #expect(card.spoken.hasSuffix("Checked 7:39 AM"))
    }

    @Test("A command of the card's own running: Checking, the ↻ dimmed, and no dot over it")
    func commandRunning() throws {
        let s = CpCardSurfaceParityTests.state("ACCEPT_PENDING")
        var snap = Self.snap(s)
        snap.working = true
        snap.statusLine = "Accepting…"
        snap.stale = true
        let card = try #require(CpCardModel.widget(snap, stage: Self.stage(s), now: Self.now))
        #expect(card.working != nil)
        #expect(card.freshness.checking)
        #expect(card.stampWord == "Checking")
        #expect(!card.freshness.showsCheckFailed, "in flight hides the failed dot (BeaconPanelHeader)")
        #expect(card.spoken.hasSuffix("Checking 7:39 AM"))
    }

    @Test("A step's choice sending: Checking too (its working key alone)")
    func stepSending() throws {
        let s = CpCardSurfaceParityTests.state("ACCEPT_PENDING")
        let snap = Self.snap(s)
        let request = try #require(CpConfirmRequest(kind: .accept, origin: "o", autoMode: nil))
        let context = CpConfirmContext(site: "Harbor Garage", address: "", chargers: 2, snoozesLeft: 1, autoArmed: true,
                                       charger: snap.goTo, siteChargers: 2)
        let open = cpOpenPendingConfirm(request, surface: .widget, context: context, token: "t", now: Self.now)
        let choice = try #require(open.content.choices.first?.step)
        let sending = open.sending(choice, runId: "r", requestIds: ["q"], now: Self.now)
        let asking = try #require(CpCardModel.widget(snap, stage: Self.stage(s), confirm: open, now: Self.now))
        let loading = try #require(CpCardModel.widget(snap, stage: Self.stage(s), confirm: sending, confirmPhase: .loading,
                                                      now: Self.now))
        #expect(!asking.freshness.checking)
        #expect(loading.working != nil && loading.freshness.checking)
    }

    @Test("The last check failed, kept data shown: the amber dot")
    func checkFailed() throws {
        let s = CpCardSurfaceParityTests.state("WAITING")
        var snap = Self.snap(s)
        snap.stale = true
        let card = try #require(CpCardModel.widget(snap, stage: Self.stage(s), now: Self.now))
        #expect(card.freshness.checkFailed && card.freshness.showsCheckFailed)
        #expect(card.stampWord == "Checked")
    }

    @Test("The Live Activity has no ↻: its card is always settled")
    func liveIsSettled() {
        let card = CpCardModelTests.live(CpCardSurfaceParityTests.state("ACCEPT_PENDING"))
        #expect(card.freshness == .settled)
    }

    // MARK: The gallery's sample

    @Test("The gallery's sample is an offer drawn as the one card, never the Beacon card")
    func sampleIsTheCard() throws {
        let sample = CpWidgetCardStage.sample(now: Self.now)
        let card = try #require(CpCardModel.widget(sample.snap, stage: sample.stage, now: Self.now))
        #expect(card.phase == .offer)
        #expect(card.keys.map(\.title) == ["Accept now", "Snooze"])
        #expect(sample.snap.deadline.map { $0 > Self.now } == true)
    }
}
