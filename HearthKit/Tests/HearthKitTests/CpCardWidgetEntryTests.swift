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

    @Test("A phone command's outcome is on the run card, with Auto off (QA-41, QA-68)",
          arguments: ["Joined · Auto didn't start", "Leave wasn't sent", "No response · Refresh to check"])
    func phoneOutcomeIsDrawn(line: String) throws {
        let s = CpCardSurfaceParityTests.state("WAITING")
        var snap = Self.snap(s)
        snap.statusLine = line
        let card = try #require(CpCardModel.widget(snap, stage: Self.stage(s), now: Self.now))
        #expect(card.caption == CpCardCaption(text: line, warn: true))
        #expect(card.keys.map(\.title) == ["Leave"])
        #expect(card.spoken.contains(line))
    }

    @Test("An outcome that doesn't fit takes its short form: never \"Joined\" alone, never nothing")
    func outcomeShortForm() {
        let caption = CpCardCaption(text: "Joined · Auto didn't start", warn: true, short: "Auto didn't start")
        func drawn(_ caption: CpCardCaption, room: Int) -> String? {
            cpFitCaption(caption, scales: [1, 0.8]) { text, scale, _ in Double(text.count) * scale <= Double(room) ? [text] : nil }?.text
        }
        #expect(drawn(caption, room: 26) == "Joined · Auto didn't start")
        #expect(drawn(caption, room: 20) == "Auto didn't start")
        #expect(drawn(caption, room: 12) == "Auto didn't start", "smaller, before it is lost")
        // Without a short form the line fits as every caption did before.
        #expect(drawn(CpCardCaption(text: "Joined · Auto didn't start", warn: true), room: 10) == "Joined")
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
