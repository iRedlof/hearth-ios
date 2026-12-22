import Foundation
import Testing
@testable import HearthKit

/// The iPhone ChargePoint widget acts as Android's (2026-12-08 parity review): every key that
/// Android confirms opens Hearth's matching sheet (A6–A12), a failed check or a running command
/// never turns keys off by itself (A1, A2), and in brain mode the setup keys go to the Hearth Brain
/// page while Stop waits for the brain's `stop` (B1–B5).
@Suite("ChargePoint widget keys (Android parity)")
struct CpWidgetKeyRouteTests {
    static let origin = "phone-origin"
    typealias F = CpBrainFixture

    static func card(_ state: CpState) -> CpSnapshot { F.iPhoneDisplay(state) }
    static var offer: CpSnapshot { card(F.offered) }
    static var idle: CpSnapshot { card(F.state(.notQueued)) }

    static func request(_ route: CpKeyRoute) -> CpConfirmRequest? {
        guard case .confirm(let request) = route else { return nil }
        return request
    }

    @Test func aFailedCheckLeavesEveryKeyLive() throws {
        var stale = Self.offer
        stale.stale = true
        #expect(Self.request(cpKeyRoute("accept", in: stale, origin: Self.origin))?.kind == .accept)
        #expect(Self.request(cpKeyRoute("snooze", in: stale, origin: Self.origin))?.kind == .snooze)
        var idle = Self.idle
        idle.stale = true
        #expect(Self.request(cpPrimaryKeyRoute(idle, origin: Self.origin, brainMode: false))?.kind == .join)
        #expect(Self.request(cpJoinAutoKeyRoute(idle, origin: Self.origin))?.autoMode == .join)
    }

    @Test func whileACommandRunsOnlyOpenAppTakesATap() {
        var working = Self.offer
        working.working = true
        #expect(cpKeyRoute("accept", in: working, origin: Self.origin) == .off)
        #expect(cpKeyRoute("snooze", in: working, origin: Self.origin) == .off)
        #expect(cpKeyRoute("open", in: working, origin: Self.origin) == .openApp)
        #expect(cpKeyRoute(cpCheckAgainCommand, in: working, origin: Self.origin) == .off)
    }

    @Test(arguments: [("accept", CpConfirmKind.accept), ("snooze", .snooze), ("leave", .leave),
                      ("unsnooze", .unsnooze), ("stop", .stop)])
    func androidsConfirmedKeysOpenTheirSheet(command: String, kind: CpConfirmKind) throws {
        let request = try #require(Self.request(cpKeyRoute(command, in: Self.offer, origin: Self.origin)))
        #expect(request.kind == kind)
        #expect(request.origin == Self.origin)
    }

    @Test func theKeyLinkCarriesOnlyTheOriginAndTheAutoChange() throws {
        guard case .confirm(let request) = cpKeyRoute("accept", in: Self.offer, origin: Self.origin),
              let url = request.url else {
            Issue.record("not a sheet"); return
        }
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name)
        #expect(names == ["origin"], "the charger's name comes from the card, never the link")
    }

    @Test func inBrainModeSetupNeverReachesThePhonesSignInEvenOnARawCard() {
        // Brain mode as the App Group verdict says it, whatever the card carries: a raw card, or
        // one whose origin couldn't be encoded, has no brainOrigin.
        let signedOut = Self.card(F.state(.notQueued, signedOut: true))
        #expect(signedOut.brainOrigin == nil)
        #expect(cpPrimaryKeyRoute(signedOut, origin: "", brainMode: true) == .brainPage)
        #expect(cpAutoPillRoute(signedOut, origin: "", brainMode: true) == .brainPage)
        let noLocation = Self.card(F.state(.notQueued, location: nil))
        #expect(cpPrimaryKeyRoute(noLocation, origin: "", brainMode: true) == .brainPage)
        // And outside brain mode a stale brain card's sign-in is the phone's own.
        let (stale, origin) = Self.brain(signedOut)
        #expect(cpPrimaryKeyRoute(stale, origin: origin, brainMode: false) == .signIn)
    }

    /// Keep charging is sent at once (F-105 Q6); I'm done always asks first (F-85, QA-110), unlike
    /// Android's widget.
    @Test func keepChargingStaysDirectAndImDoneAsks() {
        #expect(cpKeyRoute("still", in: Self.offer, origin: Self.origin) == .command("still"))
        #expect(Self.request(cpKeyRoute("done", in: Self.offer, origin: Self.origin))?.kind == .done)
    }

    @Test func joinOpensTheJoinSheetAndJoinWithAutoTheStartSheet() throws {
        #expect(Self.request(cpPrimaryKeyRoute(Self.idle, origin: Self.origin, brainMode: false))?.kind == .join)
        let joinAuto = try #require(Self.request(cpJoinAutoKeyRoute(Self.idle, origin: Self.origin)))
        #expect(joinAuto.kind == .auto)
        #expect(joinAuto.autoMode == .join)
    }

    @Test(arguments: [(CpAutoControl.stop, CpDesiredAutoAction.pause), (.resume, .resume), (.join, .join)])
    func theAutoPillAsksFirst(control: CpAutoControl, mode: CpDesiredAutoAction) throws {
        var card = Self.idle
        card.autoControl = control
        card.autoOn = control == .stop
        let request = try #require(Self.request(cpAutoPillRoute(card, origin: Self.origin, brainMode: false)))
        #expect(request.kind == .auto)
        #expect(request.autoMode == mode)
    }

    @Test func withoutAnOriginNoCommandKeyActs() {
        #expect(cpKeyRoute("accept", in: Self.offer, origin: "") == .off)
        #expect(cpKeyRoute("still", in: Self.offer, origin: "") == .off)
        #expect(cpPrimaryKeyRoute(Self.idle, origin: "", brainMode: false) == .off)
        #expect(cpKeyRoute("open", in: Self.offer, origin: "") == .openApp)
    }

    @Test func onThePhoneSetupKeysOpenChargePointsOwnScreens() {
        let signedOut = Self.card(F.state(.notQueued, signedOut: true))
        #expect(cpPrimaryKeyRoute(signedOut, origin: Self.origin, brainMode: false) == .signIn)
        let noLocation = Self.card(F.state(.notQueued, location: nil))
        #expect(cpPrimaryKeyRoute(noLocation, origin: Self.origin, brainMode: false) == .location)
        var pill = Self.idle
        pill.autoControl = .signin
        #expect(cpAutoPillRoute(pill, origin: "", brainMode: false) == .signIn)
    }

    // MARK: Brain mode

    static let stop = HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":9}}"#.utf8))

    static func brain(_ snap: CpSnapshot, target: HaBrainTarget? = nil, canStop: Bool? = nil,
                      stopTarget: HaBrainStopTarget? = nil) -> (CpSnapshot, String) {
        var card = snap
        card.brainOrigin = CpBrainKeyOrigin(scope: F.scope, target: target, canStop: canStop, stopTarget: stopTarget).encoded
        return (card, card.brainOrigin ?? "")
    }

    @Test func inBrainModeSignInLocationAndThePillGoToTheHearthBrainPage() {
        let (signedOut, origin) = Self.brain(Self.card(F.state(.notQueued, signedOut: true)))
        #expect(cpPrimaryKeyRoute(signedOut, origin: origin, brainMode: true) == .brainPage)
        #expect(cpAutoPillRoute(signedOut, origin: origin, brainMode: true) == .brainPage)
        let (noLocation, other) = Self.brain(Self.card(F.state(.notQueued, location: nil)))
        #expect(cpPrimaryKeyRoute(noLocation, origin: other, brainMode: true) == .brainPage)
    }

    @Test func inBrainModeStopWaitsForTheBrainsStop() throws {
        let charging = Self.card(F.state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: false),
            charging: CpCharging(sessionId: 9, powerKw: 7.4, energyKwh: 3.2, minutes: 41, canStop: true)))
        #expect(charging.keys == [CpKey(command: "stop", label: "Stop")])
        let (without, origin) = Self.brain(charging)
        #expect(cpKeyRoute("stop", in: without, origin: origin) == .off)
        let (noSession, other) = Self.brain(charging, canStop: true)
        #expect(cpKeyRoute("stop", in: noSession, origin: other) == .off, "no stopTarget: off")
        let (with, live) = Self.brain(charging, canStop: true, stopTarget: Self.stop)
        #expect(Self.request(cpKeyRoute("stop", in: with, origin: live))?.kind == .stop)
    }

    @Test func inBrainModeAnOfferKeyWithoutATargetStillSendsForTheBrainToRefuse() {
        let (card, origin) = Self.brain(Self.offer)
        #expect(Self.request(cpKeyRoute("accept", in: card, origin: origin))?.kind == .accept)
        #expect(card.brainKeyIsLive("accept"))
    }
}

@Suite("ChargePoint confirm links")
struct CpConfirmLinkTests {
    @Test(arguments: CpConfirmKind.allCases)
    func everyKindRoundTrips(kind: CpConfirmKind) throws {
        let origin = #"cp-fixture-v1:{"a":"b&c=d e+f/?#"}"#
        let request = try #require(CpConfirmRequest(kind: kind, origin: origin,
                                                    autoMode: kind == .auto ? .resume : nil))
        let url = try #require(request.url)
        #expect(url.scheme == "hearth")
        #expect(url.host == "chargepoint")
        #expect(url.path == "/\(kind.rawValue)")
        #expect(CpConfirmRequest(url: url) == request)
    }

    @Test(arguments: [
        "hearth://brain-page", "https://chargepoint/accept?origin=x", "hearth://chargepoint/start?origin=x",
        "hearth://chargepoint/accept", "hearth://chargepoint/accept?origin=", "hearth://chargepoint/auto?origin=x",
        "hearth://chargepoint/auto?origin=x&mode=sideways", "hearth://chargepoint/accept?origin=x&mode=join",
        "hearth://chargepoint/accept/extra?origin=x", "hearth://chargepoint/accept?origin=x&charger=Free%20EV",
        "hearth://chargepoint/accept?origin=x&origin=y", "hearth://chargepoint/accept?origin=x&utm=1",
    ])
    func anythingElseIsNotARequest(link: String) throws {
        #expect(CpConfirmRequest(url: try #require(URL(string: link))) == nil)
    }

    @Test func anOversizedOriginIsRefused() {
        #expect(CpConfirmRequest(kind: .accept, origin: String(repeating: "x", count: 4_097), autoMode: nil) == nil)
    }

    @Test func theDetailsLinkIsItsOwn() {
        #expect(cpIsDetailsLink(cpDetailsLink))
        #expect(CpConfirmRequest(url: cpDetailsLink) == nil)
        #expect(!cpIsDetailsLink(cpBrainPageLink))
    }
}

@Suite("ChargePoint confirm sheets (Android ChargePointConfirmActivity)")
struct CpConfirmContentTests {
    static let context = CpConfirmContext(site: "Main garage", address: "1 Main St", chargers: 4, snoozesLeft: 1,
                                          autoArmed: false, charger: "SEA41-29", acceptMode: .lastTwoMinutes)
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func content(_ kind: CpConfirmKind, mode: CpDesiredAutoAction? = nil,
                        context: CpConfirmContext = context) throws -> CpConfirmContent {
        let request = try #require(CpConfirmRequest(kind: kind, origin: "o", autoMode: mode))
        return cpConfirmContent(request, context: context, now: now)
    }

    /// The approved Join step (owner, 2026-12-12, B2): Auto-run first and orange, Join quiet, then
    /// Cancel; the sends are the old "Join & auto-run" and "Just join".
    static let joinChoices = [
        CpConfirmChoice(title: "Auto-run", step: .setAuto(.join)),
        CpConfirmChoice(title: "Join", step: .perform("join"), quiet: true),
    ]

    @Test func joinOffersAutoRunOrJoinForEveryCharger() throws {
        let sheet = try Self.content(.join)
        #expect(sheet.eyebrow == "ChargePoint · Main garage")
        #expect(sheet.title == "Join the waitlist?")
        #expect(sheet.message == "Join the line for all 4 chargers. Auto-run lets Hearth accept and snooze for you.")
        #expect(sheet.cancelTitle == "Cancel")
        #expect(sheet.listsChoices)
        #expect(sheet.choices == Self.joinChoices)
        #expect(sheet.choices.allSatisfy { $0.detail == nil }, "The widget's words are the sheet's: no extra lines")
    }

    @Test func joinWithoutAChargerCountJustJoinsTheLine() throws {
        for chargers in [0, -1] {
            var context = Self.context
            context.chargers = chargers
            let sheet = try Self.content(.join, context: context)
            #expect(sheet.title == "Join the waitlist?")
            #expect(sheet.message == "Join the line. Auto-run lets Hearth accept and snooze for you.", "\(chargers) chargers")
            #expect(sheet.choices == Self.joinChoices)
        }
    }

    @Test func joinAtASingleChargerSaysItInTheSingular() throws {
        var context = Self.context
        context.chargers = 1
        let sheet = try Self.content(.join, context: context)
        #expect(sheet.message == "Join the line for the 1 charger. Auto-run lets Hearth accept and snooze for you.")
        #expect(sheet.choices == Self.joinChoices)
    }

    /// Settings' captions name the Join step's orange key by its new title, never the old one.
    @Test func settingsCaptionsNameTheAutoRunKey() throws {
        let autoRun = try #require(try Self.content(.join).choices.first?.title)
        #expect(autoRun == "Auto-run")
        #expect(CpSettingsAutoText.joinFirst == "Off · Turns on when you join: choose “Auto-run” on the ChargePoint card")
        #expect(CpSettingsAutoText.toggleSubtitle == "When you choose “Auto-run” on the ChargePoint card, Hearth takes the plug, snoozes once, then tells you to drive")
        #expect(CpSettingsAutoText.alertsWhileAutoRuns == "Only when you chose “Auto-run” on the ChargePoint card.")
        for caption in [CpSettingsAutoText.joinFirst, CpSettingsAutoText.toggleSubtitle, CpSettingsAutoText.alertsWhileAutoRuns] {
            #expect(caption.contains(autoRun))
            #expect(!caption.contains("Join & auto-run"))
        }
    }

    /// The Join step's rename leaves the Auto pill's "Start auto-run?" body (#136) as it was.
    @Test func startAutoRunKeepsItsAcceptModeBody() throws {
        let sheet = try Self.content(.auto, mode: .join)
        #expect(sheet.message == "You are not in the waitlist. Join, accept offers near their deadline, snooze once when allowed, then get an alert to plug in.")
    }

    @Test func theAutoPillsThreeSheets() throws {
        let start = try Self.content(.auto, mode: .join)
        #expect(start.title == "Start auto-run?")
        #expect(start.message == "You are not in the waitlist. Join, accept offers near their deadline, snooze once when allowed, then get an alert to plug in.")
        #expect(start.choices == [CpConfirmChoice(title: "Join & start auto", step: .setAuto(.join))])
        let resume = try Self.content(.auto, mode: .resume)
        #expect(resume.title == "Resume auto-run?")
        #expect(resume.message == "Continue from the current phase. Your deadline, place and used snooze stay unchanged.")
        #expect(resume.choices == [CpConfirmChoice(title: "Resume auto", step: .setAuto(.resume))])
        let stop = try Self.content(.auto, mode: .pause)
        #expect(stop.title == "Stop auto-run?")
        #expect(stop.message == "Keep your place, charger and snooze history. Future automatic actions stop; a request already sent may finish.")
        #expect(stop.choices == [CpConfirmChoice(title: "Stop auto", step: .setAuto(.pause))])
        #expect([start, resume, stop].allSatisfy { $0.cancelTitle == "Cancel" && !$0.listsChoices })
    }

    @Test func autoJoinMessageReflectsRightAwayMode() throws {
        var rightAwayContext = Self.context
        rightAwayContext.acceptMode = .rightAway
        let sheet = try Self.content(.auto, mode: .join, context: rightAwayContext)
        #expect(sheet.title == "Start auto-run?")
        #expect(sheet.message == "You are not in the waitlist. Join, accept offers right away, snooze once when allowed, then get an alert to plug in.")
        #expect(sheet.choices == [CpConfirmChoice(title: "Join & start auto", step: .setAuto(.join))])
    }

    @Test func autoJoinMessageReflectsLastTwoMinutesMode() throws {
        var lastTwoMinutesContext = Self.context
        lastTwoMinutesContext.acceptMode = .lastTwoMinutes
        let sheet = try Self.content(.auto, mode: .join, context: lastTwoMinutesContext)
        #expect(sheet.title == "Start auto-run?")
        #expect(sheet.message == "You are not in the waitlist. Join, accept offers near their deadline, snooze once when allowed, then get an alert to plug in.")
        #expect(sheet.choices == [CpConfirmChoice(title: "Join & start auto", step: .setAuto(.join))])
    }

    @Test func autoJoinMessageUsesNeutralCopyWhenModeUnknown() throws {
        var unknownModeContext = Self.context
        unknownModeContext.acceptMode = nil
        let sheet = try Self.content(.auto, mode: .join, context: unknownModeContext)
        #expect(sheet.title == "Start auto-run?")
        #expect(sheet.message == "You are not in the waitlist. Join, accept offers for you, snooze once when allowed, then get an alert to plug in.")
        #expect(sheet.choices == [CpConfirmChoice(title: "Join & start auto", step: .setAuto(.join))])
    }

    @Test func brainRecordAcceptModeFlowsToConfirmContext() throws {
        // End-to-end: brain record with rightAway → confirm context → "right away" copy
        let snapshot = """
        {"now":"2024-01-01T12:00:00Z","phone":{"version":1,"state":{"queue":"idle"},"display":{"site":"Test Site","checked":"Just now"}},
         "settings":{"acceptMode":"rightAway","watchOnly":false}}
        """.data(using: .utf8)!
        let read = CpBrainSnapshotRead(json: snapshot)
        #expect(read.account?.acceptMode == .rightAway)

        // Verify context built with rightAway uses "right away" copy
        var rightAwayContext = Self.context
        rightAwayContext.acceptMode = .rightAway
        let sheet = try Self.content(.auto, mode: .join, context: rightAwayContext)
        #expect(sheet.message.contains("right away"))
        #expect(!sheet.message.contains("near their deadline"))
    }

    @Test func acceptNamesTheCharger() throws {
        let sheet = try Self.content(.accept)
        #expect(sheet.eyebrow == "It's your turn to charge")
        #expect(sheet.title == "Accept SEA41-29?")
        #expect(sheet.message == "Once you accept, it's held for you while you go and plug in.")
        #expect(sheet.cancelTitle == "Not yet")
        #expect(sheet.choices == [CpConfirmChoice(title: "Accept", step: .perform("accept"))])
        for name in [nil, "  "] as [String?] {
            var unnamed = Self.context
            unnamed.charger = name
            #expect(try Self.content(.accept, context: unnamed).title == "Accept the charger?")
        }
    }

    @Test func snoozeOffersChargePointsThreeLengths() throws {
        let sheet = try Self.content(.snooze)
        #expect(sheet.eyebrow == "1 snooze left")
        #expect(sheet.title == "Snooze for")
        #expect(sheet.message == "The next person gets this one while your place in line is kept. When the snooze ends, you're next for the first charger that frees up.")
        #expect(sheet.listsChoices)
        #expect(sheet.choices.map(\.title) == ["10 min", "30 min", "60 min"])
        #expect(sheet.choices.map(\.step) == [.perform("snooze", snoozeMinutes: 10), .perform("snooze", snoozeMinutes: 30),
                                              .perform("snooze", snoozeMinutes: 60)])
        #expect(sheet.choices[0].detail == "back in line at " + HearthTimeFormatter.shortTime(Self.now.addingTimeInterval(600)))
        var two = Self.context
        two.snoozesLeft = 2
        #expect(try Self.content(.snooze, context: two).eyebrow == "2 snoozes left")
        var unknown = Self.context
        unknown.snoozesLeft = nil
        #expect(try Self.content(.snooze, context: unknown).eyebrow == "ChargePoint · Main garage")
    }

    @Test func leaveRejoinAndStopAskFirst() throws {
        let leave = try Self.content(.leave)
        #expect(leave.title == "Leave the waitlist?")
        #expect(leave.message == "You'll lose your place in line.")
        #expect(leave.choices == [CpConfirmChoice(title: "Leave", step: .perform("leave"), destructive: true)])
        var armed = Self.context
        armed.autoArmed = true
        #expect(try Self.content(.leave, context: armed).message == "You'll lose your place in line, and the auto-run ends with it.")
        let rejoin = try Self.content(.unsnooze)
        #expect(rejoin.title == "Rejoin the line now?")
        #expect(rejoin.message == "Your snooze ends now: you're next for the first charger that frees up.")
        #expect(rejoin.choices == [CpConfirmChoice(title: "Rejoin", step: .perform("unsnooze"))])
        let stop = try Self.content(.stop)
        #expect(stop.title == "Stop charging?")
        #expect(stop.message == "Your session ends; unplug and move your car when you're ready.")
        #expect(stop.choices == [CpConfirmChoice(title: "Stop", step: .perform("stop"), destructive: true)])
    }
}

@Suite("ChargePoint brain mode (Android parity)")
struct CpBrainAndroidParityTests {
    typealias F = CpBrainFixture
    static let target = HaBrainTarget(phase: "ACCEPT_PENDING", stationIds: .value([101, 102, 103, 104]),
                                      deviceId: .value(101), port: .value(1), startMs: .value(1_799_999_985_000))

    static func snapshot(_ state: CpState, target: HaBrainTarget? = nil, capabilities: [String: Any]? = nil,
                         stopTarget: [String: Any]? = nil) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: F.body(state)) as? [String: Any])
        object["target"] = target.map(\.jsonObject) ?? NSNull()
        if let capabilities { object["capabilities"] = capabilities }
        if let stopTarget { object["stopTarget"] = stopTarget }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    @Test func stopIsABrainWordAndSnoozeTakesItsLength() {
        #expect(CpBrainCommandRequest.action("stop") == CpBrainCommandRequest(word: "stop", minutes: nil, feedbackName: "stop"))
        #expect(CpBrainCommandRequest.action("stop")?.takesTarget == false)
        #expect(CpBrainCommandRequest.action("snooze", snoozeMinutes: 10)?.minutes == 10)
        #expect(CpBrainCommandRequest.action("snooze")?.minutes == 60)
        #expect(CpBrainCommandRequest.action("snooze", snoozeMinutes: 15) == nil)
        #expect(CpBrainCommandRequest.action("accept", snoozeMinutes: 10) == nil)
    }

    static let stop = HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":9}}"#.utf8))

    @Test func stopIsSentOnlyWhenTheBrainHasItAndNamesTheSession() async {
        let sent = Words()
        let refused = Words()
        for (canStop, stop) in [(nil, Self.stop), (false, Self.stop), (true, nil), (true, Self.stop)] as [(Bool?, HaBrainStopTarget?)] {
            let origin = CpBrainKeyOrigin(scope: F.scope, target: nil, canStop: canStop, stopTarget: stop).encoded ?? ""
            await CpCommandRoute.perform("stop", origin: origin, scope: F.scope, brainMode: true,
                                         brain: { request, target in
                                             sent.add(request.word + (target == nil ? "" : "+offer")
                                                      + (request.stopTarget.map { " session \($0.sessionId)" } ?? ""))
                                         },
                                         refuse: { _, line in refused.add(line) }, phone: { Issue.record("phone") })
        }
        #expect(sent.all == ["stop session 9"])
        #expect(refused.all == Array(repeating: CpBrainCommandText.stopUnavailable, count: 3))
    }

    @Test func stopGoesOutWithTheStopTargetAndNeverWithoutOne() async throws {
        let stop = try #require(Self.stop)
        let sent = Words()
        let calls = CpBrainCommandCalls(send: { word, _, _, _ in sent.add("offer-path " + word); return .accepted(requestId: "x") },
                                        snapshotJson: { Data() },
                                        sendStop: { _, target in sent.add("stop \(target.sessionId)"); return .accepted(requestId: "x") })
        var request = try #require(CpBrainCommandRequest.action("stop"))
        #expect(await CpBrainCommandRun.run(request, target: nil, calls: calls, window: 0.2) == .failed(CpBrainCommandText.stopUnavailable))
        request.stopTarget = stop
        _ = await CpBrainCommandRun.run(request, target: nil, calls: calls, window: 0.2)
        #expect(sent.all == ["stop 9"])
    }

    @Test func aChosenSnoozeLengthGoesToTheBrain() async {
        let minutes = Words()
        let origin = CpBrainKeyOrigin(scope: F.scope, target: Self.target).encoded ?? ""
        await CpCommandRoute.perform("snooze", origin: origin, scope: F.scope, brainMode: true, snoozeMinutes: 30,
                                     brain: { request, _ in minutes.add("\(request.minutes ?? 0)") },
                                     refuse: { _, line in Issue.record(Comment(rawValue: line)) }, phone: { Issue.record("phone") })
        #expect(minutes.all == ["30"])
    }

    @Test func theSnapshotSaysWhetherTheBrainCanStop() async throws {
        let charging = F.state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: false),
            charging: CpCharging(sessionId: 9, powerKw: 7.4, energyKwh: 3.2, minutes: 41, canStop: true))
        #expect(CpBrainViewDecoder.canStop(try Self.snapshot(charging, capabilities: ["auto": true, "stop": true])))
        #expect(!CpBrainViewDecoder.canStop(try Self.snapshot(charging, capabilities: ["auto": true])))
        #expect(!CpBrainViewDecoder.canStop(try Self.snapshot(charging)))
        let read = await F.read(try Self.snapshot(charging, capabilities: ["stop": true], stopTarget: ["sessionId": 9]), store: nil)
        #expect(read.canStop)
        #expect(read.stopTarget?.sessionId == 9)
        let card = CpBrainCard.actionable(read, scope: F.scope, feedback: nil, now: F.t0)
        #expect(card.keys == [CpKey(command: "stop", label: "Stop")], "Android's Stop, not Open app")
        #expect(card.brainKeyIsLive("stop"))
        #expect(card.brainOrigin.flatMap(CpBrainKeyOrigin.decode)?.stopTarget?.sessionId == 9)
        let noSession = CpBrainCard.actionable(await F.read(try Self.snapshot(charging, capabilities: ["stop": true]),
                                                            store: nil), scope: F.scope, feedback: nil, now: F.t0)
        #expect(!noSession.brainKeyIsLive("stop"), "a brain with stop but no session to stop: off")
        let old = CpBrainCard.actionable(await F.read(try Self.snapshot(charging), store: nil), scope: F.scope,
                                         feedback: nil, now: F.t0)
        #expect(old.keys == [CpKey(command: "stop", label: "Stop")])
        #expect(!old.brainKeyIsLive("stop"), "drawn, off, until the brain has stop")
    }

    @Test func signedOutAndNoLocationKeepAndroidsCards() async throws {
        let signedOut = await F.read(try Self.snapshot(F.state(.notQueued, signedOut: true)), store: nil)
        #expect(signedOut.display.bigAnswer == "Sign in")
        #expect(signedOut.display.actionLabel == "Sign in")
        let card = CpBrainCard.actionable(signedOut, scope: F.scope, feedback: nil, now: F.t0)
        #expect(card.autoControl == .signin, "the pill opens the Hearth Brain page")
        #expect(cpPrimaryKeyRoute(card, origin: card.brainOrigin ?? "", brainMode: true) == .brainPage)
        let noLocation = await F.read(try Self.snapshot(F.state(.notQueued, location: nil)), store: nil)
        #expect(noLocation.display.bigAnswer == "Set up")
        #expect(noLocation.display.actionLabel == "Choose location")
    }

    @Test func anUnreachableBrainKeepsTheLastCardWithLiveKeys() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = F.viewStore(directory)
        let good = await F.read(try Self.snapshot(F.offered, target: Self.target), store: store)
        let failed = await F.failing(HaError(HaBrainText.unreachable, code: 503), store: store, at: F.t0.addingTimeInterval(60))
        #expect(failed.failure == CpBrainFailure.unreachable)
        #expect(failed.display.stale)
        #expect(failed.display.keys == good.display.keys)
        #expect(failed.display.site == good.display.site)
        #expect(failed.display.checkedAt == good.display.checkedAt, "Saved data: the last reading's time")
        #expect(failed.display.sub == CpBrainText.unreachableLine)
        #expect(failed.target == Self.target)
        let card = CpBrainCard.actionable(failed, scope: F.scope, feedback: nil, now: F.t0.addingTimeInterval(60))
        let origin = try #require(card.brainOrigin.flatMap(CpBrainKeyOrigin.decode))
        #expect(origin.target == Self.target)
        #expect(Self.request(cpKeyRoute("accept", in: card, origin: card.brainOrigin ?? ""))?.kind == .accept)
    }

    /// QA-105 (F-105 Q10, CPB-UPDATE): "Update Hearth Brain"'s key opens the Hearth Brain page,
    /// where the brain is updated, never the ChargePoint app, whichever mode the phone is in.
    @Test func updateHearthBrainOpensTheBrainPageNeverChargePoint() async throws {
        let tooOld = await F.read(try F.brainBody(now: F.t0, phone: nil), store: nil)
        #expect(tooOld.display.setupSentence == CpBrainText.updateBrain)
        #expect(tooOld.display.primary == .brainPage)
        #expect(tooOld.display.actionLabel == cpBrainPageActionLabel)
        let kept = CpBrainNotice.updateBrain(from: F.iPhoneDisplay(F.offered), checkedAt: F.t0)
        for brainMode in [true, false] {
            #expect(cpPrimaryKeyRoute(tooOld.display, origin: "", brainMode: brainMode) == .brainPage)
            #expect(cpPrimaryKeyRoute(kept, origin: "", brainMode: brainMode) == .brainPage)
        }
    }

    @Test func withNoCardYetAnUnreachableBrainIsStillANotice() async {
        let failed = await F.failing(HaError(HaBrainText.unreachable, code: 503), store: nil)
        #expect(failed.display.setupSentence == CpBrainText.unreachable)
        #expect(CpBrainCard.actionable(failed, scope: F.scope, feedback: nil, now: F.t0).brainOrigin == nil)
        #expect(cpPrimaryKeyRoute(failed.display, origin: "", brainMode: true) == .openApp)
        let haSignIn = await F.failing(HaError("Signed out: sign in again", code: 401), store: nil)
        #expect(cpPrimaryKeyRoute(haSignIn.display, origin: "", brainMode: true) == .openHearth)
    }

    static func request(_ route: CpKeyRoute) -> CpConfirmRequest? {
        guard case .confirm(let request) = route else { return nil }
        return request
    }
}

@Suite("ChargePoint details sheet (Android cpDiscoveryRows)")
struct CpDetailRowsTests {
    typealias F = CpBrainFixture

    @Test func anOfferListsWhatAndroidsSheetDoes() {
        let display = F.iPhoneDisplay(F.offered)
        let rows = cpDetailRows(display, state: F.offered)
        let names = rows.map(\.name)
        #expect(names.prefix(5) == ["Building", "Account", "Auto", "Charger", "State"])
        #expect(rows.first { $0.name == "Building" }?.value == display.site)
        #expect(rows.first { $0.name == "Account" }?.value == "driver")
        #expect(rows.first { $0.name == "Auto" }?.value == "Off")
        #expect(rows.first { $0.name == "Charger" }?.value == "MG-29 P3")
        #expect(rows.first { $0.name == "Snoozes left" }?.value == "1")
        #expect(rows.first { $0.name == "Deadline" }?.value == HearthTimeFormatter.shortTime(display.deadline ?? .distantPast))
        #expect(rows.last?.name == "Checked at")
        #expect(!cpDetailSummary(display).isEmpty)
    }

    /// F-86b: no Deadline row for an overdue card (OVER_STAYED keeps its deadline only so "Now" is
    /// drawn), nor for any deadline already past; a future one is still listed.
    @Test func noDeadlineRowWhenOverdueOrAlreadyPast() {
        let overdue = F.state(.inLine(place: nil, state: "OVER_STAYED", stations: 20, offer: F.offer(600), auto: false))
        for at in [F.t0, F.t0 + 1200] {
            let rows = cpDetailRows(F.iPhoneDisplay(overdue, now: at), state: overdue, now: at)
            #expect(!rows.contains { $0.name == "Deadline" }, "OVER_STAYED: no Deadline row")
        }
        let held = F.state(.inLine(place: nil, state: "PENDING_PLUG_IN", stations: 20, offer: F.offer(600), auto: false),
                           snoozesLeft: 1)
        let before = cpDetailRows(F.iPhoneDisplay(held, now: F.t0), state: held, now: F.t0)
        #expect(before.contains { $0.name == "Deadline" }, "a future deadline is listed")
        // A card drawn before the deadline, read after it (the sheet open past its time).
        let late = cpDetailRows(F.iPhoneDisplay(held, now: F.t0), state: held, now: F.t0 + 1200)
        #expect(!late.contains { $0.name == "Deadline" }, "a deadline already past is not")
    }

    @Test func signedOutSaysSoAndAnUnknownAllowanceIsUnknown() {
        let state = F.state(.notQueued, signedOut: true)
        let rows = cpDetailRows(F.iPhoneDisplay(state), state: state)
        #expect(rows.first { $0.name == "Account" }?.value == "Signed out")
        #expect(rows.first { $0.name == "Snoozes left" }?.value == "Unknown")
        // The levels are in the Details section (F-107).
        #expect(cpDetailsSection(F.iPhoneDisplay(state), state: state, run: nil)
            .contains { $0.name == "Level P2" && $0.value == "3 free of 20 plugs" })
    }
}

private final class Words: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = []
    func add(_ word: String) { lock.lock(); words.append(word); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return words }
}
