import Foundation
import Testing
@testable import HearthKit

/// QA-109 (P1, F-103 / F-105): no tap on the ChargePoint Live Activity or the expanded island opens
/// Hearth. Rejoin, Stop and I'm done ask in the row (F-85); Keep charging acts at once (F-105 Q6);
/// Sign in opens the Hearth Brain page (Q9); a key with nothing to send is drawn inert (Q11).
/// QA-110 (P2): the widget's I'm done asks first too; Keep charging stays direct.
@Suite("The ChargePoint Live Activity's keys act in place (QA-109, QA-110)")
struct CpLiveTapTargetsTests {
    typealias S = CpCardSurfaceParityTests
    static let now = CpCardModelTests.now
    static let origin = "origin-x"

    static func live(_ s: CpState, origin: String = Self.origin) throws -> CpCardModel {
        let c = try #require(cpLiveContent(s, origin: origin, checkedAt: now))
        return CpCardModel.live(c, account: nil, now: now)
    }

    static func actions(_ s: CpState, origin: String = Self.origin) throws -> [String: CpCardKeyAction] {
        Dictionary(uniqueKeysWithValues: try live(s, origin: origin).keys.map { ($0.title, $0.action) })
    }

    @Test("LA-19-REJOIN: Rejoin asks in the row, then rejoins")
    func rejoinAsks() throws {
        let keys = try Self.actions(S.state("PASS"))
        #expect(keys["Rejoin"] == .liveAsk(.unsnooze, origin: Self.origin))
        #expect(keys["Leave"] == .liveAsk(.leave, origin: Self.origin))
    }

    @Test("LA-23-STOP: Stop asks in the row")
    func stopAsks() throws {
        #expect(try Self.actions(S.state("CHARGING", charging: S.session))["Stop"] == .liveAsk(.stop, origin: Self.origin))
    }

    @Test("LA-21-KEEP / LA-21-DONE: Keep charging acts at once; I'm done asks in the row", arguments: ["CHARGING_FAULT", "DIB_PLUG_OUT"])
    func notChargingKeys(_ status: String) throws {
        let keys = try Self.actions(S.state(status))
        #expect(keys["Keep charging"] == .liveCommand("still", origin: Self.origin))
        #expect(keys["I'm done"] == .liveAsk(.done, origin: Self.origin))
    }

    @Test("LA-X-LAPSED-SIGNIN: Sign in opens the Hearth Brain page; Open app opens ChargePoint")
    func lapsedSignIn() throws {
        let keys = try Self.actions(S.state("CHARGING", charging: S.session, signedOut: true))
        #expect(keys["Sign in"] == .brainPage)
        #expect(keys[cpOpenAppKeyLabel] == .openApp)
    }

    @Test("LA-ALL-INERT: with no origin every key but Open app, Check again and Sign in is inert")
    func noOriginIsInert() throws {
        for state in [S.state("ACCEPT_PENDING"), S.state("PASS"), S.state("CHARGING_FAULT"),
                      S.state("CHARGING", charging: S.session)] {
            for (title, action) in try Self.actions(state, origin: "") {
                #expect([.inert, .openApp, .check, .brainPage].contains(action), "\(title): \(action)")
            }
        }
    }

    /// QA-520: ChargePoint names a session but no waitlist entry (left out, or gone), so the brain names no target.
    @Test("Charging with no origin draws Open app, never a Stop that does nothing", arguments: ["CHARGING", nil])
    func noOriginNeverDrawsADeadStop(_ status: String?) throws {
        let state = S.state(status, charging: S.session)
        let keys = try Self.live(state, origin: "").keys
        #expect(keys.map(\.title) == [cpOpenAppKeyLabel])
        #expect(keys.map(\.action) == [.openApp])
    }

    @Test("With no origin only Stop gives way to Open app: every other stage keeps its keys (QA-520)",
          arguments: ["ACCEPT_PENDING", "PASS", "CHARGING_FAULT"])
    func onlyStopGivesWay(_ status: String) throws {
        let without = try Self.live(S.state(status), origin: "").keys.map(\.title)
        #expect(without == (try Self.live(S.state(status)).keys.map(\.title)))
        #expect(!without.contains(cpOpenAppKeyLabel))
    }

    @Test("Charging with an origin keeps Stop, and the widget keeps its own with or without one (QA-520)",
          arguments: ["CHARGING", nil])
    func stopStaysElsewhere(_ status: String?) throws {
        let state = S.state(status, charging: S.session)
        let live = try Self.live(state).keys
        #expect(live.map(\.title) == ["Stop"])
        #expect(live.map(\.action) == [.liveAsk(.stop, origin: Self.origin)])
        for origin in [CpWidgetTapTargetsTests.origin, ""] {
            let widget = try #require(CpWidgetTapTargetsTests.widget(state, origin: origin))
            #expect(widget.keys.map(\.title) == ["Stop"], "the widget, origin \"\(origin)\"")
        }
    }

    @Test("No Live Activity key opens Hearth: every key asks, acts, opens ChargePoint or the Brain page",
          arguments: CpLiveIslandKeysTests.states.indices)
    func noKeyOpensHearth(_ index: Int) throws {
        let (name, state, _) = CpLiveIslandKeysTests.states[index]
        for key in try Self.live(state).keys {
            switch key.action {
            case .liveAsk, .liveCommand, .check: continue
            case .openApp: #expect(key.title == cpOpenAppKeyLabel, "\(name): \(key.title)")
            case .brainPage: #expect(key.title == "Sign in", "\(name): \(key.title)")
            default: Issue.record("\(name): \(key.title) is \(key.action)")
            }
        }
    }

    /// #288 review (critical): a step opens only on a key the content draws, and the content's own
    /// `keys` list has no Rejoin, Stop or I'm done, so their steps were never drawn ("the card
    /// changed under it"). Every step the row asks now draws on its own stage.
    @Test("Each of the six steps draws on its stage (QA-109)", arguments: [
        ("accept", "ACCEPT_PENDING"), ("snooze", "ACCEPT_PENDING"), ("leave", "WAITING"),
        ("unsnooze", "PASS"), ("stop", "CHARGING"), ("done", "CHARGING_FAULT"), ("done", "DIB_PLUG_OUT"),
    ])
    func eachStepDraws(_ kind: String, _ status: String) throws {
        let s = status == "CHARGING" ? S.state(status, charging: S.session) : S.state(status)
        let c = try #require(cpLiveContent(s, origin: Self.origin, checkedAt: Self.now))
        let step = CpLiveStep(kind: kind, token: "t")
        let until = Self.now.addingTimeInterval(20)
        let drawn = cpLiveCardStepContent(shown: c, stored: nil, step: step, origin: Self.origin, until: until, now: Self.now)
        #expect(drawn.pendingStep == step, "\(kind) on \(status)")
        // Its row: Not yet, then the step's own key, in the card's words.
        let card = CpCardModel.live(drawn, account: nil, now: Self.now)
        #expect(card.keys.first?.title == cpCardNotYet, "\(kind) on \(status): \(card.keys.map(\.title))")
        // Another target, or a key the card does not draw there, opens nothing.
        #expect(cpLiveCardStepContent(shown: c, stored: nil, step: step, origin: "other", until: until, now: Self.now)
            .pendingStep == nil)
    }

    @Test("A step for a key the stage does not draw opens nothing")
    func stepForAnAbsentKey() throws {
        let c = try #require(cpLiveContent(S.state("PASS"), origin: Self.origin, checkedAt: Self.now))
        let drawn = cpLiveCardStepContent(shown: c, stored: nil, step: CpLiveStep(kind: "stop", token: "t"),
                                          origin: Self.origin, until: Self.now.addingTimeInterval(20), now: Self.now)
        #expect(drawn.pendingStep == nil)
    }

    @Test("The island's keys are the card's: Rejoin, Keep charging, I'm done and Stop act there too")
    func islandKeysFollow() throws {
        let c = try #require(cpLiveContent(S.state("CHARGING_FAULT"), origin: Self.origin, checkedAt: Self.now))
        #expect(cpLiveIslandKeys(c, now: Self.now).keys.map(\.action)
            == [.liveCommand("still", origin: Self.origin), .liveAsk(.done, origin: Self.origin)])
    }

    // MARK: QA-110: the widget

    @Test("CPW-21-DONE / CPW-22-DONE: the widget's I'm done opens its step; Keep charging is sent at once",
          arguments: ["CHARGING_FAULT", "DIB_PLUG_OUT"])
    func widgetDoneAsks(_ status: String) throws {
        let s = S.state(status)
        let snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: Self.now)
        let card = try #require(CpCardModel.widget(snap, state: s, sessionKw: nil, autoSnoozeFailed: false,
                                                   keyOrigin: Self.origin, brainMode: true, now: Self.now))
        let done = try #require(CpConfirmRequest(kind: .done, origin: Self.origin, autoMode: nil))
        #expect(card.keys.map(\.action) == [.widgetRoute(.command("still"), origin: Self.origin),
                                            .widgetRoute(.confirm(done), origin: Self.origin)])
    }

    // MARK: I'm done's step

    @Test("I'm done's step: Not yet, then I'm done, which sends done")
    func doneStep() throws {
        let request = try #require(CpConfirmRequest(kind: .done, origin: Self.origin, autoMode: nil))
        let context = CpConfirmContext(site: "Harbor Garage", address: "", chargers: 2, snoozesLeft: 1, autoArmed: true)
        let content = cpConfirmContent(request, context: context, now: Self.now)
        #expect(content.cancelTitle == "Not yet")
        #expect(content.choices.map(\.step) == [.perform("done")])
        #expect(cpCardStepCaption(.done, autoOn: true) == "Tap I'm done again to end charging")
        #expect(cpConfirmWorkingLabel(.perform("done")) == "Finishing…")
        #expect(cpConfirmFailedTitle(.perform("done")) == "Couldn't finish")
    }

    // MARK: Stop's session (the Live Activity's origin names none)

    static let target = HaBrainTarget(phase: "CHARGING", stationIds: .value([101]), deviceId: .value(101), port: .value(1),
                                      startMs: .null)
    static let stop = HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":42}}"#.utf8))

    static func record(scope: String = "s", target: HaBrainTarget? = Self.target, canStop: Bool? = true,
                       stop: HaBrainStopTarget? = Self.stop) -> CpBrainViewRecord {
        let snap = cpSnapshot(S.state("CHARGING", charging: S.session), email: "alex", checkedAt: "7:39 AM", now: now)
        return CpBrainViewRecord(scope: scope, brainNow: now, state: nil, display: snap, requestedAt: now, receivedAt: now,
                                 target: target, canStop: canStop, stopTarget: stop)
    }

    @Test("LA-23-STOP: the Live Activity's Stop is sent with the kept answer's session, when it is that card's")
    func stopTakesTheSession() throws {
        let origin = try #require(CpBrainKeyOrigin(scope: "s", target: Self.target).encoded)
        let withStop = try #require(CpBrainKeyOrigin.decode(CpBrainCard.stopOrigin(origin, record: Self.record())))
        #expect(withStop.stopIsLive)
        #expect(withStop.stopTarget == Self.stop)
        #expect(withStop.target == Self.target && withStop.scope == "s")
        // Another account, another card, a brain without Stop, or no session: unchanged.
        for other in [Self.record(scope: "t"), Self.record(target: nil), Self.record(canStop: false), Self.record(stop: nil)] {
            #expect(CpBrainCard.stopOrigin(origin, record: other) == origin)
        }
        #expect(CpBrainCard.stopOrigin(origin, record: nil) == origin)
        #expect(CpBrainCard.stopOrigin("phone-origin", record: Self.record()) == "phone-origin", "the phone's own origin")
    }

    /// A counter the read closure bumps, so a test sees how often the brain was read.
    final class Reads: @unchecked Sendable {
        var count = 0
        var record: CpBrainViewRecord?
        init(_ record: CpBrainViewRecord?) { self.record = record }
    }

    @Test("Stop's session: from the kept answer with no read; with none, the brain read once first")
    func liveStopOriginReadsOnlyWhenItMust() async throws {
        let origin = try #require(CpBrainKeyOrigin(scope: "s", target: Self.target).encoded)
        // Kept: no read.
        let kept = Reads(Self.record())
        let fromKept = await CpBrainCard.liveStopOrigin(origin, kept: { kept.record }, read: { kept.count += 1 })
        #expect(CpBrainKeyOrigin.decode(fromKept)?.stopIsLive == true && kept.count == 0)
        // None kept: read once, then the fresh answer's session.
        let fresh = Reads(nil)
        let afterRead = await CpBrainCard.liveStopOrigin(origin, kept: { fresh.record },
                                                         read: { fresh.count += 1; fresh.record = Self.record() })
        #expect(CpBrainKeyOrigin.decode(afterRead)?.stopIsLive == true && fresh.count == 1)
        // Still none after the read: unchanged (the route then says why), one read only.
        let never = Reads(nil)
        #expect(await CpBrainCard.liveStopOrigin(origin, kept: { never.record }, read: { never.count += 1 }) == origin)
        #expect(never.count == 1)
        // The phone's own origin, or one that already names its session: no read.
        let none = Reads(nil)
        #expect(await CpBrainCard.liveStopOrigin("phone-origin", kept: { none.record }, read: { none.count += 1 }) == "phone-origin")
        let live = try #require(CpBrainKeyOrigin(scope: "s", target: Self.target, canStop: true, stopTarget: Self.stop).encoded)
        #expect(await CpBrainCard.liveStopOrigin(live, kept: { none.record }, read: { none.count += 1 }) == live)
        #expect(none.count == 0)
    }

    @Test("Keep charging's working word on the Live Activity")
    func keepChargingWorkingWord() {
        #expect(cpLiveWorkingWord("still") == "Keeping on…")
        #expect(cpConfirmWorkingLabel(.perform("still")) == "Keeping on…")
    }
}

/// QA-109's source guards: the Lock Screen card and the expanded island open nothing by themselves;
/// only the compact and minimal island keep their tap (F-105 Q2).
@Suite("The ChargePoint Live Activity opens Hearth only from the compact island (QA-109 source)")
struct CpLiveTapSourceTests {
    static func source(_ path: String) throws -> String {
        try CpWidgetTapSourceTests.source(path)
    }

    @Test("The Lock Screen card has no widgetURL and lies on the catcher; each expanded region too")
    func lockScreenAndExpanded() throws {
        let widget = try Self.source("HearthWidgets/CpLiveActivityWidget.swift")
        let lock = try #require(widget.range(of: "ActivityConfiguration(for: CpLiveActivityAttributes.self) { context in"))
        let island = try #require(widget.range(of: "} dynamicIsland: { context in"))
        let lockScreen = widget[lock.upperBound..<island.lowerBound]
        #expect(!lockScreen.contains("widgetURL"), "a widgetURL opens Hearth on any Lock Screen tap off a key")
        #expect(lockScreen.contains("CpLiveTapCatcher()"))
        let regions = widget.components(separatedBy: "DynamicIslandExpandedRegion(").dropFirst()
        #expect(regions.count == 3)
        for region in regions {
            let block = region.prefix(400)
            #expect(region.hasPrefix(".leading) { Self.caught(") || region.hasPrefix(".trailing) { Self.caught(")
                    || (region.hasPrefix(".bottom) {") && block.contains("CpLiveTapCatcher()")), "\(region.prefix(60))")
        }
        // The system timers take a tap past a catcher under them: each carries one on top.
        let islandViews = try Self.source("Shared/CpLiveIslandViews.swift")
        #expect(islandViews.contains("CpLiveClock(deadline: deadline, drawnFor: drawnFor).overlay { CpLiveTapCatcher() }"))
        #expect(islandViews.contains("CpLiveTimeBar(deadline: deadline, drawnFor: drawnFor).overlay { CpLiveTapCatcher() }"))
        // One widgetURL: the compact and minimal island's (F-105 Q2), landing on the details card.
        #expect(widget.components(separatedBy: ".widgetURL(").count == 2)
        #expect(widget.contains(".widgetURL(cpDetailsLink)"))
    }

    @Test("No card key links to Hearth's details sheet")
    func noKeyOpensDetails() throws {
        let view = try Self.source("Shared/CpCard/CpCardView.swift")
        let keys = try #require(view.range(of: "struct CpCardKeyButton"))
        #expect(!view[keys.lowerBound...].contains("cpDetailsLink"))
        #expect(view[keys.lowerBound...].contains("Button(intent: CpCommandIntent(command, origin: origin, surface: .liveActivity))"))
    }

    @Test("The Live Activity's catcher runs a plain AppIntent in the extension")
    func catcherIsPlain() throws {
        let catcher = try CpWidgetTapSourceTests.block(try Self.source("Shared/CpWidgetTapCatcher.swift"),
                                                       from: "struct CpLiveBlankTapIntent")
        #expect(catcher.contains(": AppIntent") && !catcher.contains("LiveActivityIntent"))
        #expect(catcher.contains("openAppWhenRun: Bool { false }"))
    }
}
