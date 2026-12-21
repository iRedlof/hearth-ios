import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-73 (F-98b): the phone's own Live Activity content equals the brain's push of the same state,
/// field for field (floors, sessionKw from the brain's own read, sessionMinutes, doneKind, lineKind,
/// signInLapsed), and every card the phone builds itself says its hero kind and its one action.
@Suite struct CpCardParityTests {
    typealias F = CpBrainFixture

    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("brain/Tests/BrainCoreTests/Fixtures/phone-live", isDirectory: true)

    static func store() -> CpBrainViewStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-card-parity-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return F.viewStore(url)
    }

    static let cases = ["in-line-floors", "blocked", "overdue", "charging", "charging-kw-only", "charging-lapsed",
                        "charging-lapsed-signed-in", "charging-unstoppable",
                        "held-snooze-failed"]

    /// The brain's phone view goes through the phone's own read and record; the content the phone
    /// builds from the kept record is the brain's pushed content.
    @Test(arguments: Self.cases)
    func thePhoneBuildsWhatTheBrainPushes(_ name: String) async throws {
        let url = Self.folder.appendingPathComponent("\(name).json")
        let pair = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let phone = try #require(pair["phone"])
        let brain = try JSONDecoder().decode(CpLiveContent.self,
                                             from: JSONSerialization.data(withJSONObject: try #require(pair["live"])))
        let store = Self.store()
        _ = await F.read(try F.brainBody(now: F.t0, phone: phone), store: store)
        let record = try #require(store.current(scope: F.scope, since: nil), "\(name)")
        let mine = try #require(record.liveContent(origin: ""), "\(name)")
        #expect(mine == brain, "\(name): the phone's content is the brain's")
    }

    /// QA-84: the brain's REAL pushes (`BrainPhonePushParityTests`): a phone run driven end to end,
    /// each stage's content as the brain sent it to APNs (its real key origin included) beside the
    /// snapshot the phone read at that moment.
    static let pushFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("brain/Tests/BrainCoreTests/Fixtures/phone-push", isDirectory: true)
    static let pushCases = ["in-line", "offer", "charging"]

    /// The older (`phone-live`) fixtures carry no target, so neither side's keys have an origin. They
    /// are drawn both ways (#282 re-review): with that empty origin, as production draws a payload
    /// trimmed past its budget (`cpLiveContent` drops the origin), and with this one route-only
    /// origin on both sides, for their keys' routes and the reroute check. The real origin is
    /// compared by the `phone-push` cases, never set there.
    static let routeOnlyOrigin = "route-only-fixture"

    /// The origins a case is drawn with: a real push its own; an older fixture "" and route-only.
    static func origins(_ name: String) -> [Bool] { Self.pushCases.contains(name) ? [true] : [false, true] }

    /// The stages whose drawn keys ask in the row (`liveAsk`), so the reroute check runs on them.
    /// (Overdue has none to reroute: Open app. Charging's Stop asks in the row since QA-109.)
    static let asking: Set<String> = ["in-line-floors", "blocked", "held-snooze-failed", "in-line", "offer",
                                      "charging", "charging-kw-only"]

    /// The brain's pushed content and the phone's local start from the same answer, each with its
    /// OWN origin: the push's as the brain sent it, the phone's as its controller gives its keys
    /// (`CpBrainCard.keyOrigin(record) ?? ""`). Never one origin set on both sides (QA-84), except
    /// the explicit route-only origin of the older fixtures, which have none. `drawnAt`: the real
    /// push's own time (its offer still running), else the fixtures' `t0`.
    static func pushedAndLocal(_ name: String, routeOnly: Bool = true) async throws
        -> (pushed: CpLiveContent, local: CpLiveContent, drawnAt: Date) {
        let real = Self.pushCases.contains(name)
        let url = (real ? Self.pushFolder : Self.folder).appendingPathComponent("\(name).json")
        let pair = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let pushed = try JSONDecoder().decode(CpLiveContent.self,
                                              from: JSONSerialization.data(withJSONObject: try #require(pair["live"])))
        let store = Self.store()
        let scope = real ? try #require(pair["scope"] as? String) : F.scope
        let body = real ? try JSONSerialization.data(withJSONObject: try #require(pair["snapshot"]))
                        : try F.brainBody(now: F.t0, phone: try #require(pair["phone"]))
        _ = await CpBrainRead.read(scope: scope, store: store, since: nil, clock: { F.t0 }, snapshotJson: { body })
        let record = try #require(store.current(scope: scope, since: nil), "\(name)")
        var local = try #require(record.liveContent(origin: CpBrainCard.keyOrigin(record) ?? ""), "\(name)")
        guard !real else { return (pushed, local, try #require(pushed.updatedAt, "\(name): pushed at")) }
        #expect(pushed.origin.isEmpty && local.origin.isEmpty, "\(name): an older fixture has no origin")
        guard routeOnly else { return (pushed, local, F.t0) }
        var routed = pushed
        routed.origin = Self.routeOnlyOrigin
        local.origin = Self.routeOnlyOrigin
        return (routed, local, F.t0)
    }

    /// QA-84: the phone builds exactly what the brain pushed, its key origin compared as sent.
    @Test(arguments: Self.pushCases)
    func thePhoneBuildsTheBrainsRealPushOriginAndAll(_ name: String) async throws {
        let (pushed, local, _) = try await Self.pushedAndLocal(name)
        #expect(!pushed.origin.isEmpty, "\(name): a real push names its target")
        #expect(local.origin == pushed.origin, "\(name): the phone's keys go where the brain's do")
        #expect(local == pushed, "\(name): the phone's content is the brain's push\nLOCAL \(local)\nPUSHED \(pushed)")
    }

    static func card(_ c: CpLiveContent, at now: Date, stale: Bool) -> CpCardModel {
        CpCardModel.live(cpLiveDrawn(c, stale: stale), account: "person", now: now)
    }

    /// QA-73 PR 4 (F-101): the Live Activity draws `CpCardView` from its content, so the brain's
    /// push and the phone's local start must draw the same card, keys and routes included: fresh,
    /// an hour on (what ran out), and stale (`cpLiveDrawn`). A real push is drawn at its own time
    /// (its offer still running) as well as at the fixtures' `t0`.
    @Test(arguments: Self.cases + Self.pushCases)
    func thePushedContentDrawsTheSameCardAsALocalStart(_ name: String) async throws {
        for routeOnly in Self.origins(name) {
            let (pushed, local, drawnAt) = try await Self.pushedAndLocal(name, routeOnly: routeOnly)
            for now in Set([drawnAt, drawnAt.addingTimeInterval(3600), F.t0, F.t0.addingTimeInterval(3600)]).sorted() {
                for stale in [false, true] {
                    let a = Self.card(pushed, at: now, stale: stale), b = Self.card(local, at: now, stale: stale)
                    #expect(a == b, "\(name) origin \"\(local.origin)\" at \(now) stale \(stale)")
                    #expect(a.keys.map(\.action) == b.keys.map(\.action), "\(name): the keys' routes")
                }
            }
        }
    }

    /// The comparison above can fail: a pushed content changed in what it draws (its site), or in
    /// where its keys go (its origin, for a stage whose keys ask), is no longer the local start's card.
    @Test(arguments: Self.cases + Self.pushCases)
    func theParityFailsWhenOneSideDiffers(_ name: String) async throws {
        for routeOnly in Self.origins(name) {
            let (pushed, local, at) = try await Self.pushedAndLocal(name, routeOnly: routeOnly)
            let origin = local.origin
            var moved = pushed
            moved.site = "Somewhere else"
            #expect(Self.card(moved, at: at, stale: false) != Self.card(local, at: at, stale: false), "\(name): site")
            let asks = Self.card(local, at: at, stale: false).keys.contains {
                if case .liveAsk(_, let o) = $0.action { return o == origin }
                return false
            }
            // With no origin a key never asks (it can't name its target); with one, the asking stages do.
            #expect(asks == (!origin.isEmpty && Self.asking.contains(name)),
                    "\(name) origin \"\(origin)\": its keys ask (\(asks)), so its reroute is checked")
            if asks {
                var rerouted = pushed
                rerouted.origin = origin + "-other"
                #expect(Self.card(rerouted, at: at, stale: false) != Self.card(local, at: at, stale: false), "\(name): origin")
            }
        }
    }

    /// #282 review: the real offer, drawn while it runs (at its push's own time): Accept asks in
    /// the row with the PUSHED origin, on the pushed card and on the phone's local start alike.
    @Test func theRealOffersAcceptGoesToThePushedOrigin() async throws {
        let (pushed, local, at) = try await Self.pushedAndLocal("offer")
        for content in [pushed, local] {
            let card = Self.card(content, at: at, stale: false)
            #expect(card.elapsed == nil, "drawn before its deadline")
            #expect(card.keys.contains { $0.action == .liveAsk(.accept, origin: pushed.origin) },
                    "Accept goes to \(pushed.origin): \(card.keys.map(\.action))")
        }
    }

    /// The kW-only reading: ChargePoint's own reading has no power; the brain's read stands in, on
    /// both sides.
    @Test func aKwOnlyReadingCarriesTheBrainsPower() async throws {
        let url = Self.folder.appendingPathComponent("charging-kw-only.json")
        let pair = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let store = Self.store()
        _ = await F.read(try F.brainBody(now: F.t0, phone: try #require(pair["phone"])), store: store)
        let record = try #require(store.current(scope: F.scope, since: nil))
        #expect(record.state?.charging?.powerKw == nil, "ChargePoint gave no power")
        #expect(record.sessionKw == 5.9)
        #expect(record.liveContent(origin: "")?.sessionKw == 5.9)
    }

    // MARK: - Every card the phone builds says its kinds

    @Test func everyPhoneBuiltCardSaysItsHeroKindAndAction() {
        let at = F.t0
        let cards: [(String, CpSnapshot)] = [
            ("unreachable", CpBrainNotice.unreachable(from: nil, checkedAt: at)),
            ("notAllowed", CpBrainNotice.notAllowed(from: nil, checkedAt: at)),
            ("updateHearth", CpBrainNotice.updateHearth(from: nil, checkedAt: at)),
            ("updateBrain", CpBrainNotice.updateBrain(from: nil, checkedAt: at)),
            ("notReadYet", CpBrainNotice.notReadYet(from: nil, checkedAt: at)),
            ("notLinked", CpBrainNotice.notLinked(from: nil, checkedAt: at)),
            ("haSignIn", CpBrainNotice.haSignIn(from: nil, checkedAt: at)),
            ("homeCheck", CpHomeCheck.card),
        ]
        for (name, card) in cards {
            #expect(card.answerKind == .words, "\(name)")
            #expect(card.primary != nil, "\(name)")
            #expect(card.primary?.label == card.actionLabel, "\(name): the words are the kind's")
        }
        #expect(CpBrainNotice.notLinked(from: nil, checkedAt: at).primary == .openHearth)
        #expect(CpBrainNotice.haSignIn(from: nil, checkedAt: at).primary == .openHearth)
        #expect(CpBrainNotice.unreachable(from: nil, checkedAt: at).primary == .open)
        #expect(cpBrainPageActionLabel == CpPrimaryAction.brainPage.label)
    }

    /// A brain card the phone keeps after a failed check keeps the brain's kinds.
    @Test func aKeptBrainCardKeepsItsKinds() async throws {
        let store = Self.store()
        let view = CpBrainPhoneView(state: F.offered, display: F.iPhoneDisplay(F.offered, now: F.t0), observedAt: F.t0)
        _ = await F.read(try F.brainBody(now: F.t0, phone: try F.phoneJson(view)), store: store)
        let last = try #require(store.current(scope: F.scope, since: nil)).display
        #expect(last.answerKind != nil)
        let kept = CpBrainNotice.unreachable(from: last, checkedAt: F.t0)
        #expect(kept.heroKind == last.heroKind && kept.primaryAction == last.primaryAction)
    }

    // MARK: - The owed end while lapsed (F-98b)

    static let site = CpLocation(name: "Building 3", address: "", deviceIds: [1],
                                 bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
    static func lapsedCharging() -> CpState {
        CpState(signedOut: true, account: cpAccount(hasSession: false, expired: false), location: site, now: nil,
                waitlist: .notQueued,
                charging: CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 2.5, minutes: 10, canStop: true, miles: nil,
                                     seconds: nil, vehicle: nil, charger: "MG - 29 P3"),
                autoOn: false)
    }

    /// While lapsed, what is live is unknown: no end is owed, and none is dropped for it.
    @Test func aLapsedReadOwesNoEndAndKeepsTheCard() throws {
        let shown = try #require(cpLiveContent(Self.lapsedCharging(), checkedAt: F.t0))
        #expect(cpLiveEndVerdict(state: Self.lapsedCharging(), stateUpdatedAt: nil, stateCheckedAt: F.t0, shown: shown,
                                 startedHereAt: nil) == .signInLapsed)
        let idle = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: Self.site,
                           now: nil, waitlist: .notQueued, charging: nil, autoOn: false)
        var signedInCharging = Self.lapsedCharging()
        signedInCharging.signedOut = false
        signedInCharging.account = cpAccount(hasSession: true, expired: false)
        #expect(cpLiveEndVerdict(state: signedInCharging, stateUpdatedAt: nil, stateCheckedAt: F.t0, shown: shown,
                                 startedHereAt: nil, signInLapsed: true) == .signInLapsed,
                "signed in again, still charging, no good read yet")
        #expect(cpLiveEndVerdict(state: idle, stateUpdatedAt: nil, stateCheckedAt: F.t0, shown: shown, startedHereAt: nil,
                                 signInLapsed: true) != .signInLapsed, "the lapse applies only while charging (F-98a)")
        let card = CpLiveCard(id: "a", accountName: nil, content: shown, startedHereAt: nil)
        let plan = cpLiveWakeEnds([card], state: Self.lapsedCharging(), accountName: nil, origin: "", checkedAt: F.t0,
                                  updatedAt: nil, now: F.t0.addingTimeInterval(600))
        #expect(plan.ends.isEmpty, "kept while lapsed")
        // After a good reading (signed in, nothing live), the end is owed and paid.
        let paid = cpLiveWakeEnds([card], state: idle, accountName: nil, origin: "", checkedAt: F.t0.addingTimeInterval(900),
                                  updatedAt: nil, now: F.t0.addingTimeInterval(900))
        #expect(paid.ends.map(\.id) == ["a"])
    }

    /// The cap: 60 min with no good reading, a wake ends the lapsed card.
    @Test func aWakeEndsALapsedCardAtTheCap() throws {
        let shown = try #require(cpLiveContent(Self.lapsedCharging(), checkedAt: F.t0))
        let card = CpLiveCard(id: "a", accountName: nil, content: shown, startedHereAt: nil)
        let plan = cpLiveWakeEnds([card], state: Self.lapsedCharging(), accountName: nil, origin: "", checkedAt: F.t0,
                                  updatedAt: nil, now: F.t0.addingTimeInterval(CP_LIVE_LAPSE_CAP_SECONDS))
        #expect(plan.ends.map(\.id) == ["a"])
    }
}

/// F-98b re-review: past the 60 min cap the end is OWED on every phone path, the foreground's
/// refresh (`cpLiveOwedEnd`) and a tokenless card's (`cpLiveTokenlessReplacement`) included.
@Suite struct CpLapseCapPathsTests {
    typealias F = CpBrainFixture

    @Test func theForegroundEndsALapsedCardAt61Minutes() throws {
        let state = CpCardParityTests.lapsedCharging()
        let shown = try #require(cpLiveContent(state, checkedAt: F.t0))
        let at61 = F.t0.addingTimeInterval(61 * 60)
        let decided = cpLiveDecide(state, origin: "", current: shown, canStart: true, offerAlert: false,
                                   checkedAt: F.t0, now: at61)
        #expect(decided == .end(final: nil), "the read ends it past the cap")
        #expect(cpLiveOwedEnd(decided, state: state, stateUpdatedAt: nil, stateCheckedAt: F.t0, shown: shown,
                              startedHereAt: nil, now: at61) == decided, "and that end is owed: it goes")
        #expect(cpLiveEndVerdict(state: state, stateUpdatedAt: nil, stateCheckedAt: F.t0, shown: shown,
                                 startedHereAt: nil, now: at61) == .owed)
        // Before the cap the same read keeps it (lapsed: nothing known).
        let at30 = F.t0.addingTimeInterval(30 * 60)
        #expect(cpLiveEndVerdict(state: state, stateUpdatedAt: nil, stateCheckedAt: F.t0, shown: shown,
                                 startedHereAt: nil, now: at30) == .signInLapsed)
    }

    @Test func aTokenlessLapsedCardIsEndedAtTheCap() throws {
        let state = CpCardParityTests.lapsedCharging()
        let shown = try #require(cpLiveContent(state, checkedAt: F.t0))
        let at61 = F.t0.addingTimeInterval(61 * 60)
        #expect(cpLiveTokenlessReplacement(.end(final: nil), state: state, stateUpdatedAt: nil, stateCheckedAt: F.t0,
                                           shown: shown, now: at61) != nil, "replaced by its end, not left")
        #expect(cpLiveTokenlessReplacement(.end(final: nil), state: state, stateUpdatedAt: nil, stateCheckedAt: F.t0,
                                           shown: shown, now: F.t0.addingTimeInterval(600)) == nil, "kept before")
    }
}
