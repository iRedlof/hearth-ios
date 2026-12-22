import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The Live Activity and alerts in brain mode, once Hearth Brain pushes them (Phase 3b, I5–I6):
/// the brain's content state is the app's `CpLiveContent`, an activity the brain started is
/// adopted and never doubled, and the phone posts no local copy of an alert the brain sends.
@Suite struct CpLivePushTests {
    private typealias F = CpBrainFixture

    /// Copied from brain/Tests/BrainCoreTests/Fixtures/push/content-state.json (the brain's
    /// `contentStateIsTheAppsEncoding` golden), as the phone fixtures are copied.
    private static var golden: URL {
        get throws {
            try #require(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/push/content-state.json"))
        }
    }

    /// The brain's own copy, when this checkout has it.
    private static let brainGolden = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("brain/Tests/BrainCoreTests/Fixtures/push/content-state.json")

    // MARK: - The content state (I5)

    /// ActivityKit decodes a pushed `content-state` with a default `JSONDecoder` into the
    /// activity's `ContentState` (`CpLiveActivityAttributes.ContentState == CpLiveContent`).
    @Test func brainGoldenContentStateDecodes() throws {
        let content = try JSONDecoder().decode(CpLiveContent.self, from: Data(contentsOf: Self.golden))
        #expect(content == CpLiveContent(
            phase: .offer, word: "You're up", deadline: Date(timeIntervalSinceReferenceDate: 818_000_000),
            level: "P3", charger: "MG-29", site: "Building 3", snoozesLeft: 1, autoOn: true,
            origin: #"hearth-brain-v1:{"scope":"scope-home","target":{"deviceId":16235001,"phase":"ACCEPT_PENDING"}}"#,
            checkedAt: Date(timeIntervalSinceReferenceDate: 817_999_400)))
        // The keys read it as this account's brain card, for the offer it shows.
        let origin = try #require(CpBrainKeyOrigin.decode(content.origin))
        #expect(origin.scope == "scope-home")
        #expect(origin.target?.phase == "ACCEPT_PENDING")
        #expect(content.keys.map(\.command) == ["accept", "snooze"])
        #expect(content.encodedSize <= CpLiveContent.payloadBudgetBytes)
    }

    /// The copy must not drift from the brain's golden.
    @Test func theCopyIsTheBrainsGolden() throws {
        guard FileManager.default.fileExists(atPath: Self.brainGolden.path) else { return }
        #expect(try Data(contentsOf: Self.golden) == Data(contentsOf: Self.brainGolden))
    }

    /// The type name and its one field are the brain's push-to-start `attributes-type` and
    /// `attributes` (`CpLiveActivityAttributes` in the app).
    @Test func attributesWireNames() {
        #expect(CpLiveWire.attributesType == "CpLiveActivityAttributes")
        #expect(CpLiveWire.accountNameKey == "accountName")
    }

    // MARK: - Adoption (I5)

    @Test func pushStartedActivityIsNotDoubled() throws {
        let state = F.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 4, offer: F.offer(165), auto: true),
                            autoOn: true, snoozesLeft: 1)
        let origin = try #require(CpBrainKeyOrigin(scope: F.scope, target: nil).encoded)
        // What the brain pushed to start: the iPhone's own content for its phone view.
        let pushed = try #require(cpLiveContent(state, origin: origin, checkedAt: F.t0))
        // The app's foreground sync finds it showing: the same read changes nothing ...
        #expect(cpLiveDecide(state, origin: origin, current: pushed, canStart: true, offerAlert: false,
                             checkedAt: F.t0) == .none)
        // ... a newer read updates it, and an older one never replaces it; none starts another.
        let newer = cpLiveDecide(state, origin: origin, current: pushed, canStart: true, offerAlert: false,
                                 checkedAt: F.t0.addingTimeInterval(60))
        #expect(newer == .update(try #require(cpLiveContent(state, origin: origin, checkedAt: F.t0.addingTimeInterval(60))),
                                 alert: false))
        #expect(cpLiveDecide(state, origin: origin, current: pushed, canStart: true, offerAlert: false,
                             checkedAt: F.t0.addingTimeInterval(-60)) == .none)
    }

    // MARK: - One activity (review I-2)

    private typealias Shown = CpLiveAdoption.Shown

    /// Started by push while the app started its own: the one the brain can update is kept, even
    /// when the other is listed first or newer.
    @Test func theActivityTheBrainCanUpdateIsKept() {
        let t = F.t0
        let local = Shown(id: "local", hasPushToken: false, checkedAt: t.addingTimeInterval(60))
        let pushed = Shown(id: "pushed", hasPushToken: true, checkedAt: t)
        #expect(CpLiveAdoption.duplicates(showing: [local, pushed]) == ["local"])
        #expect(CpLiveAdoption.duplicates(showing: [pushed, local]) == ["local"])
    }

    @Test func amongActivitiesWithTokensTheNewestIsKept() {
        let t = F.t0
        let older = Shown(id: "older", hasPushToken: true, checkedAt: t)
        let newer = Shown(id: "newer", hasPushToken: true, checkedAt: t.addingTimeInterval(60))
        let unknown = Shown(id: "unknown", hasPushToken: true, checkedAt: nil)
        #expect(CpLiveAdoption.duplicates(showing: [newer, older, unknown]) == ["older", "unknown"])
    }

    @Test func withNoTokenTheFirstIsKept() {
        let a = Shown(id: "a", hasPushToken: false, checkedAt: nil)
        let b = Shown(id: "b", hasPushToken: false, checkedAt: F.t0)
        #expect(CpLiveAdoption.duplicates(showing: [a, b]) == ["b"])
        #expect(CpLiveAdoption.duplicates(showing: [a]).isEmpty)
        #expect(CpLiveAdoption.duplicates(showing: []).isEmpty)
    }

    /// QA-03: iOS never handed Hearth the update token of an activity the brain started by push
    /// (iOS 27 Simulator, background and foreground alike, 2026-12-17), so in the foreground the app
    /// starts its own beside it, and that one is kept even before its token comes.
    @Test func withNoTokenTheAppsOwnActivityIsKeptOverOneStartedByPush() {
        let pushed = Shown(id: "pushed", hasPushToken: false, checkedAt: F.t0, startedHere: false)
        let own = Shown(id: "own", hasPushToken: false, checkedAt: F.t0, startedHere: true)
        #expect(CpLiveAdoption.duplicates(showing: [pushed, own]) == ["pushed"])
        #expect(CpLiveAdoption.duplicates(showing: [own, pushed]) == ["pushed"])
        let updatable = Shown(id: "updatable", hasPushToken: true, checkedAt: F.t0)
        #expect(CpLiveAdoption.duplicates(showing: [own, updatable]) == ["own"], "a token still wins")
    }

    @Test func onlyAPushStartedActivityWithNoTokenIsReplacedInTheForeground() {
        #expect(CpLiveAdoption.replacesTokenless(hasPushToken: false, startedHere: false, canStart: true, brainMode: true))
        #expect(!CpLiveAdoption.replacesTokenless(hasPushToken: true, startedHere: false, canStart: true, brainMode: true))
        #expect(!CpLiveAdoption.replacesTokenless(hasPushToken: false, startedHere: true, canStart: true, brainMode: true),
                "the app's own activity is never replaced (no push entitlement: it never gets a token)")
        #expect(!CpLiveAdoption.replacesTokenless(hasPushToken: false, startedHere: false, canStart: false, brainMode: true),
                "the background cannot start one")
        #expect(!CpLiveAdoption.replacesTokenless(hasPushToken: false, startedHere: false, canStart: true, brainMode: false))
    }

    // MARK: - Replacing the brain's tokenless activity on first open (QA-03 review)

    /// What the app does with the brain's tokenless activity at its first foreground sync: the
    /// same `cpLiveDecide` it runs for any showing activity, then `CpLiveAdoption.replacement`.
    private static func firstOpen(_ state: CpState, shown: CpLiveContent, updatedAt: Date?) -> CpLiveAdoption.Replacement {
        let action = cpLiveDecide(state, origin: "", current: shown, canStart: true, offerAlert: false,
                                  checkedAt: F.t0, updatedAt: updatedAt)
        return CpLiveAdoption.replacement(for: action, shown: shown)
    }

    /// The brain push-started it while the owner was in line, and the first open comes later.
    private static let pushedInLine = CpLiveContent(phase: .inLine, word: "In line", place: 1, chargers: 43,
                                                    site: "MG1", autoOn: false, origin: "",
                                                    checkedAt: F.t0.addingTimeInterval(-600),
                                                    updatedAt: F.t0.addingTimeInterval(-600))

    private static let charging = CpCharging(sessionId: 9, powerKw: 7.2, energyKwh: 4.1, minutes: 40, canStop: true,
                                             charger: "MG-29 P3")

    @Test func aFirstOpenWhileChargingReplacesItWithTheChargingState() throws {
        // Charging, in the line (ChargePoint's waitlist reads CHARGING) and out of it.
        for waitlist in [CpWaitlist.inLine(place: nil, state: "CHARGING", stations: 0, offer: nil, auto: false), .notQueued] {
            let replacement = Self.firstOpen(F.state(waitlist, charging: Self.charging), shown: Self.pushedInLine,
                                             updatedAt: F.t0)
            guard case .replace(let content) = replacement else {
                Issue.record("\(waitlist): \(replacement), never left frozen on In line #1")
                continue
            }
            #expect(content.phase == .charging)
            #expect(content.kwh == 4.1)
        }
    }

    @Test func aFirstOpenWhileHeldReplacesItWithTheHold() throws {
        let held = CpWaitlist.inLine(place: nil, state: "PENDING_PLUG_IN", stations: 43, offer: F.offer(1200), auto: false)
        guard case .replace(let content) = Self.firstOpen(F.state(held), shown: Self.pushedInLine, updatedAt: F.t0) else {
            Issue.record("held: not replaced")
            return
        }
        #expect(content.phase == .held)
    }

    @Test func aFirstOpenAfterLeaveEndsItAtOnce() {
        #expect(Self.firstOpen(F.state(.notQueued), shown: Self.pushedInLine, updatedAt: F.t0) == .end(final: nil),
                "never a tokenless activity left behind")
        #expect(Self.firstOpen(F.state(.notQueued, signedOut: true), shown: Self.pushedInLine, updatedAt: F.t0)
                == .end(final: nil))
    }

    /// Charged and done: the Complete card is left a while, as `cpLiveDecide` leaves it, and the
    /// tokenless one is ended with it rather than replaced.
    @Test func aFirstOpenWhenDoneEndsItWithTheCompleteCard() {
        let done = CpWaitlist.inLine(place: nil, state: "PENDING_PLUG_OUT", stations: 0, offer: nil, auto: false)
        guard case .end(let final?) = Self.firstOpen(F.state(done), shown: Self.pushedInLine, updatedAt: F.t0) else {
            Issue.record("done: not ended with its final card")
            return
        }
        #expect(final.phase == .done)
    }

    /// The cached brain view is older than what the brain pushed (by the brain's state time): the
    /// replacement starts from the pushed content, never putting the older state back.
    @Test func olderCachedContentNeverReplacesNewerPushedContent() throws {
        let pushedOffer = CpLiveContent(phase: .offer, word: "You're up", deadline: F.t0.addingTimeInterval(900),
                                        level: "P3", charger: "MG-29", site: "MG1", autoOn: false, origin: "",
                                        checkedAt: F.t0, updatedAt: F.t0)
        let olderInLine = F.state(.inLine(place: 2, state: "WAITING", stations: 43, offer: nil, auto: false))
        #expect(Self.firstOpen(olderInLine, shown: pushedOffer, updatedAt: F.t0.addingTimeInterval(-60))
                == .replace(pushedOffer))
        // Newer cached content wins.
        guard case .replace(let newer) = Self.firstOpen(olderInLine, shown: pushedOffer,
                                                        updatedAt: F.t0.addingTimeInterval(60)) else {
            Issue.record("newer cache: not replaced")
            return
        }
        #expect(newer.phase == .inLine && newer.place == 2)
    }

    @Test func aFirstOpenWhileSnoozedReplacesItWithTheSnooze() throws {
        let snoozed = CpWaitlist.inLine(place: 3, state: "PASS", stations: 43, offer: nil, auto: false)
        guard case .replace(let content) = Self.firstOpen(F.state(snoozed, snoozesLeft: 0), shown: Self.pushedInLine,
                                                          updatedAt: F.t0) else {
            Issue.record("snoozed: not replaced")
            return
        }
        #expect(content.phase == .snoozed)
    }

    /// Review: an offer alert rides on the replacement only as Hearth's notification (a start can't
    /// carry it), and only when there is a replacement; a run that is over posts nothing.
    @Test func thePendingOfferAlertIsPostedOnlyForAReplacement() {
        #expect(CpLiveAdoption.Replacement.replace(Self.pushedInLine).postsPendingAlert)
        #expect(!CpLiveAdoption.Replacement.end(final: nil).postsPendingAlert)
        #expect(!CpLiveAdoption.Replacement.end(final: Self.pushedInLine).postsPendingAlert)
    }

    /// Review: the app's own start failed (Live Activities off, a refusal): the tokenless one ends,
    /// so it neither stays frozen nor is retried at every foreground.
    @Test func aFailedReplacementStartEndsTheTokenlessOne() {
        #expect(!CpLiveAdoption.keepsTokenless(afterStart: .failed))
        #expect(!CpLiveAdoption.keepsTokenless(afterStart: .activitiesOff))
        #expect(CpLiveAdoption.keepsTokenless(afterStart: .started), "started: the duplicate check ends it")
    }

    // MARK: - Tokenless only after a grace (review of #204)

    /// A fake clock that moves only when the wait sleeps.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time: Date
        init(_ time: Date) { self.time = time }
        var now: Date { lock.withLock { time } }
        func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
    }

    /// A device's foreground push-start reaches the app before its token: not tokenless yet. The
    /// token comes at 1 s, within the 3 s grace: kept, nothing restarted.
    @Test func aTokenThatComesWithinTheGraceKeepsTheActivity() async {
        let clock = Clock(F.t0)
        let tokenless = await CpLiveAdoption.confirmsTokenless(firstSeen: F.t0, hasToken: { clock.now >= F.t0 + 1 },
                                                               now: { clock.now }, sleep: { clock.advance($0) })
        #expect(!tokenless)
        #expect(clock.now < F.t0 + CpLiveAdoption.tokenlessGrace)
    }

    @Test func noTokenAfterTheGraceIsTokenless() async {
        let clock = Clock(F.t0)
        let tokenless = await CpLiveAdoption.confirmsTokenless(firstSeen: F.t0, hasToken: { false },
                                                               now: { clock.now }, sleep: { clock.advance($0) })
        #expect(tokenless)
        #expect(clock.now >= F.t0 + CpLiveAdoption.tokenlessGrace)
        #expect(CpLiveAdoption.tokenlessGrace == 3)
    }

    /// Re-review: a cancelled sync's `try? await Task.sleep` returns at once, so the wait must stop
    /// rather than spin out the grace. Cancelled: not judged tokenless (nothing is replaced).
    @Test func aCancelledWaitStopsAtOnceAndReplacesNothing() async {
        let clock = Clock(F.t0)
        let sleeps = Clock(F.t0)   // counts the sleeps, as a cancelled `Task.sleep` returns at once
        let wait = Task {
            await CpLiveAdoption.confirmsTokenless(firstSeen: F.t0, hasToken: { false }, now: { clock.now },
                                                   sleep: { _ in sleeps.advance(1); clock.advance(0.001) })
        }
        wait.cancel()
        let tokenless = await wait.value
        #expect(!tokenless, "cancelled: never a replacement")
        #expect(sleeps.now.timeIntervalSince(F.t0) <= 1, "no spinning through the grace")
    }

    /// Seen long ago (the background launch at its push-start): no wait at the first open.
    @Test func anActivitySeenLongAgoIsTokenlessAtOnce() async {
        let clock = Clock(F.t0)
        let tokenless = await CpLiveAdoption.confirmsTokenless(firstSeen: F.t0 - 600, hasToken: { false },
                                                               now: { clock.now }, sleep: { clock.advance($0) })
        #expect(tokenless)
        #expect(clock.now == F.t0, "no sleep")
    }

    /// Review ruling on the stale mark at app open: the old answer only marks the activity stale;
    /// the brain read that every refresh runs before its sync (`CpLiveSnapshot.fetchReporting`)
    /// stores a fresh answer, and the next sync then decides from it.
    @Test func theReadAfterAStaleMarkDrivesTheNextSync() {
        let state = F.state(.inLine(place: 1, state: "WAITING", stations: 43, offer: nil, auto: false))
        let old = F.record(state, brainNow: F.t0 - 3600)
        #expect(cpLiveBrainStep(old, now: F.t0) == .markStale)
        let fresh = F.record(state, brainNow: F.t0)
        guard case .follow(_, let followed) = cpLiveBrainStep(fresh, now: F.t0) else {
            Issue.record("a fresh read does not drive the sync")
            return
        }
        #expect(followed == state)
    }

    // MARK: - An old cache never marks a newer pushed activity stale (review I-1)

    @Test func aPushedActivityNewerThanTheCacheIsNotMarkedStale() {
        let t = F.t0
        #expect(!CpLiveAdoption.marksStale(shownCheckedAt: t.addingTimeInterval(60), cachedCheckedAt: t),
                "the brain pushed a newer reading than the phone's cache holds")
        #expect(!CpLiveAdoption.marksStale(shownCheckedAt: t, cachedCheckedAt: nil), "no cache: the push is newest")
        #expect(CpLiveAdoption.marksStale(shownCheckedAt: t, cachedCheckedAt: t))
        #expect(CpLiveAdoption.marksStale(shownCheckedAt: t.addingTimeInterval(-60), cachedCheckedAt: t))
        #expect(CpLiveAdoption.marksStale(shownCheckedAt: nil, cachedCheckedAt: t))
        #expect(CpLiveAdoption.marksStale(shownCheckedAt: nil, cachedCheckedAt: nil))
    }

    /// An activity arriving (the app's start, or the brain's push start) syncs from the cache only
    /// when the cache can drive it; otherwise only the duplicate check runs.
    @Test func anArrivalTheCacheCannotDriveOnlyEndsDuplicates() {
        #expect(CpLiveAdoption.onArrival(brainMode: true, cacheDrives: false) == .endDuplicatesOnly)
        #expect(CpLiveAdoption.onArrival(brainMode: true, cacheDrives: true) == .sync)
        #expect(CpLiveAdoption.onArrival(brainMode: false, cacheDrives: false) == .sync)
    }

    /// In brain mode a local start asks for an update token, so the brain can update and end it;
    /// outside brain mode the activity is started as today, with none.
    @Test func brainModeStartsForPush() {
        #expect(CpLiveAdoption.startsForPush(brainMode: true))
        #expect(!CpLiveAdoption.startsForPush(brainMode: false))
    }

    // MARK: - Alerts (I6)

    @Test func brainModePostsNoLocalOfferAlert() {
        let offer = cpAlertContent(.offer, who: "MG-29", by: "10:13 AM")
        #expect(!CpBrainPushAlerts.postsLocally(id: offer.id, brainMode: true))
        for alert in [CpAlert.secondOffer, .accepted, .snoozed, .driveNow, .failed, .done, .doneCharging] {
            #expect(!CpBrainPushAlerts.postsLocally(id: cpAlertContent(alert, who: "x", by: "y").id, brainMode: true))
        }
        // The brain's own ids beyond `cpAlertContent`.
        #expect(!CpBrainPushAlerts.postsLocally(id: "cp.signIn", brainMode: true))
        #expect(!CpBrainPushAlerts.postsLocally(id: "cp.runMoved", brainMode: true))
        // The phone's own nudges, and any id the brain never sends, are not the brain's.
        #expect(CpBrainPushAlerts.postsLocally(id: "commute-signin", brainMode: true))
        #expect(CpBrainPushAlerts.postsLocally(id: "cp.somethingElse", brainMode: true))
    }

    @Test func outsideBrainModeLocalAlertsStay() {
        #expect(CpBrainPushAlerts.postsLocally(id: cpAlertContent(.offer, who: "x", by: "y").id, brainMode: false))
    }

    @Test func aBrainAlertTapOpensChargePoint() {
        #expect(CpBrainPushAlerts.opensChargePoint(threadId: "cp", identifier: "cp.offer"))
        #expect(CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: "cp.done"))
        #expect(!CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: "leave-by"))
    }

    /// QA-106 (N-CP-LOCAL): the phone's own ChargePoint notifications (phone mode, `CpNotify`)
    /// open the ChargePoint details too, as a pushed alert's tap does. Every one `CpNotify` posts
    /// is in the `cp` thread, the commute sign-in nudge (no `cp.` id) included.
    @Test func aPhoneMadeChargePointNotificationOpensChargePoint() {
        for alert in [CpAlert.offer, .secondOffer, .accepted, .snoozed, .driveNow, .failed, .signedOut, .done,
                      .doneCharging, .pluggedIn] {
            let id = cpAlertContent(alert, who: "MG-29 P3", by: "9:41 AM").id
            #expect(CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: id), "\(id)")
            #expect(CpBrainPushAlerts.opensChargePoint(threadId: CpBrainPushAlerts.thread, identifier: id), "\(id)")
        }
        #expect(CpBrainPushAlerts.opensChargePoint(threadId: CpBrainPushAlerts.thread, identifier: "commute-signin"))
        // Safety and every-day alerts keep their own tap: they open Hearth (N-SAFETY).
        for id in ["leave-by", "safety-garage", "safety-lock"] {
            #expect(!CpBrainPushAlerts.opensChargePoint(threadId: "", identifier: id), "\(id)")
        }
    }

    /// Only Hearth Brain's pushed alerts show with Hearth in the foreground; the phone's own
    /// local ones keep today's (not shown while Hearth is open).
    @Test func onlyAPushedAlertIsABrainAlert() {
        #expect(CpBrainPushAlerts.isBrainAlert(threadId: "cp", identifier: "cp.offer", pushed: true))
        #expect(CpBrainPushAlerts.isBrainAlert(threadId: "", identifier: "cp.done", pushed: true))
        #expect(!CpBrainPushAlerts.isBrainAlert(threadId: "", identifier: "leave-by", pushed: true))
        #expect(!CpBrainPushAlerts.isBrainAlert(threadId: "cp", identifier: "cp.offer", pushed: false))
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The wiring the routing rule needs: `CpNotify` posts in the `cp` thread, and the tap
    /// handler presents the details sheet for any ChargePoint notification, pushed or not.
    @Test func theTapIsWiredToTheDetailsSheet() throws {
        let notify = try String(contentsOf: Self.root.appendingPathComponent("Shared/CpNotify.swift"), encoding: .utf8)
        #expect(notify.contains("content.threadIdentifier = CpBrainPushAlerts.thread"))
        let center = try String(contentsOf: Self.root.appendingPathComponent("Hearth/CpPushCenter.swift"), encoding: .utf8)
        let didReceive = try #require(center.range(of: "didReceive response: UNNotificationResponse"))
        // The handler's own body: up to the function's closing brace.
        let body = center[didReceive.upperBound...]
        let handler = String(body[..<(body.range(of: "\n    }\n")?.lowerBound ?? body.endIndex)])
        #expect(handler.contains("CpBrainPushAlerts.opensChargePoint("))
        #expect(!handler.contains("isBrainAlert"), "the tap must not require a pushed alert")
        let app = try String(contentsOf: Self.root.appendingPathComponent("Hearth/HearthApp.swift"), encoding: .utf8)
        let onTap = try #require(app.range(of: ".onChange(of: cpDetails.request"))
        #expect(String(app[onTap.upperBound...].prefix(500)).contains("presentedSheet = .chargePointDetails(UUID())"))
    }

    /// A pushed alert opens the sheet at once, from the card as last saved; the brain's fresh answer
    /// lands after (`CpBrainPlugRefresh.foreground` reads, then bumps `RefreshSignal`). The open sheet
    /// observes that signal and reads the card again, so it never stays on "in line" (#292 review).
    @Test func theOpenDetailsSheetReadsTheCardAgainOnARefresh() throws {
        let app = try String(contentsOf: Self.root.appendingPathComponent("Hearth/HearthApp.swift"), encoding: .utf8)
        let from = try #require(app.range(of: "case .chargePointDetails(_):"))
        let to = try #require(app.range(of: "case .widgetPage(let kind, _):", range: from.upperBound..<app.endIndex))
        let presented = String(app[from.upperBound..<to.lowerBound])
        #expect(presented.contains("CpLiveDetailsSheet(inert: inertTabs)"))
        #expect(!presented.contains("CpCardSource.current()"), "a card read here is read once, when the sheet opens")

        let sheets = try String(contentsOf: Self.root.appendingPathComponent("Hearth/ChargePoint/CpWidgetSheets.swift"), encoding: .utf8)
        let start = try #require(sheets.range(of: "struct CpLiveDetailsSheet: View {"))
        let rest = sheets[start.upperBound...]
        let live = String(rest[..<(rest.range(of: "\n}\n")?.lowerBound ?? rest.endIndex)])
        #expect(live.contains("@ObservedObject private var refresh = RefreshSignal.shared"))
        let body = try #require(live.range(of: "var body: some View {"))
        #expect(live[body.upperBound...].contains("CpDetailsSheet(card: inert ? nil : CpCardSource.current(),"),
                "the card is read in body, so each refresh reads it again")
        #expect(live[body.upperBound...].contains("brainMode: !inert && CpBrainModeCache.runsChargePoint, onSettings: onSettings)"),
                "who runs ChargePoint is read in body too, with the card (#291)")

        let plugs = try String(contentsOf: Self.root.appendingPathComponent("Shared/CpBrainPlugRefresh.swift"), encoding: .utf8)
        for (function, needed) in [("static func foreground() async {", "redraw: redrawAfterRead"),
                                   ("static func redrawAfterRead() async {", "RefreshSignal.shared.bump()")] {
            let from = try #require(plugs.range(of: function))
            let end = plugs.range(of: "\n    }\n", range: from.upperBound..<plugs.endIndex)?.lowerBound ?? plugs.endIndex
            #expect(plugs[from.upperBound..<end].contains(needed), "\(function)")
        }
    }
}
