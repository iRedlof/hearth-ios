import Foundation
import Testing
@testable import HearthKit

/// F-103 (owner ruling, 2026-12-20): a tap on the Home Screen ChargePoint
/// widget never opens Hearth. Its keys and ↻ act in place; a blank area or its text does nothing;
/// only an explicit key ("Open app", a sign-in or setup step) opens an app.
@Suite("The ChargePoint widget's taps act in place (F-103)")
struct CpWidgetTapTargetsTests {
    static let now = CpCardModelTests.now
    static let origin = "fixture-origin"

    static func widget(_ s: CpState, origin: String = Self.origin, brainMode: Bool = true) -> CpCardModel? {
        let snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: now)
        return CpCardModel.widget(snap, state: s, sessionKw: nil, autoSnoozeFailed: false, keyOrigin: origin,
                                  brainMode: brainMode, now: now)
    }

    /// Every run state the widget's card draws, each with Auto on and off where it matters.
    static var runStates: [(String, CpState)] {
        let st = CpCardSurfaceParityTests.self
        return [
            ("in line", st.state("WAITING")),
            ("offer", st.state("ACCEPT_PENDING")),
            ("offer, Auto on, no snooze left (the owner's card)", st.state("ACCEPT_PENDING", snoozes: 0)),
            ("offer, Auto off", st.state("ACCEPT_PENDING", auto: false)),
            ("offer, snoozes unknown", st.state("ACCEPT_PENDING", snoozes: nil)),
            ("offer, deadline unknown", st.state("ACCEPT_PENDING", unknownDeadline: true)),
            ("held", st.state("PENDING_PLUG_IN")),
            ("not charging", st.state("CHARGING_FAULT")),
            ("unplugged", st.state("PENDING_PLUG_OUT")),
            ("charging", st.state("CHARGING", charging: st.session)),
            ("overdue", st.state("OVER_STAYED")),
            ("charging, sign-in lapsed", st.state("CHARGING", charging: st.session, signedOut: true)),
        ]
    }

    /// Whether a widget key acts in place (an intent the widget runs), and, if it opens an app,
    /// that its own words say so.
    static func actsInPlaceOrSaysItOpens(_ key: CpCardKey) -> Bool {
        guard case .widgetRoute(let route, _) = key.action else { return false }
        switch route {
        case .confirm, .command, .checkAgain, .signIn, .location: return true
        // The explicit keys that open an app, by their own words.
        case .openApp: return key.title == cpOpenAppKeyLabel
        case .brainPage: return key.title == "Sign in"
        case .updateHearth: return key.title == "Update Hearth"
        case .openHearth, .excludedChargers, .off: return false
        }
    }

    @Test("The owner's offer (Auto on, no snooze left): Accept now and Leave ask in the widget")
    func ownersOfferKeys() throws {
        let card = try #require(Self.widget(CpCardSurfaceParityTests.state("ACCEPT_PENDING", snoozes: 0)))
        #expect(card.keys.map(\.title) == ["Accept now", "Leave"])
        let accept = try #require(CpConfirmRequest(kind: .accept, origin: Self.origin, autoMode: nil))
        let leave = try #require(CpConfirmRequest(kind: .leave, origin: Self.origin, autoMode: nil))
        #expect(card.keys.map(\.action) == [.widgetRoute(.confirm(accept), origin: Self.origin),
                                            .widgetRoute(.confirm(leave), origin: Self.origin)])
    }

    @Test("The offer with a snooze left: Accept now and Snooze ask in the widget")
    func offerKeys() throws {
        let card = try #require(Self.widget(CpCardSurfaceParityTests.state("ACCEPT_PENDING")))
        let snooze = try #require(CpConfirmRequest(kind: .snooze, origin: Self.origin, autoMode: nil))
        #expect(card.keys.map(\.title) == ["Accept now", "Snooze"])
        #expect(card.keys.last?.action == .widgetRoute(.confirm(snooze), origin: Self.origin))
    }

    @Test("Every run state's keys act in place, or say they open an app", arguments: runStates.map(\.0))
    func everyRunStateKeyActsInPlace(_ name: String) throws {
        let state = try #require(Self.runStates.first { $0.0 == name }?.1)
        let card = try #require(Self.widget(state), "\(name): not drawn as the one card")
        #expect(!card.keys.isEmpty || card.working != nil, "\(name): no keys")
        for key in card.keys {
            #expect(Self.actsInPlaceOrSaysItOpens(key), "\(name): \(key.title) is \(key.action)")
        }
    }

    @Test("The reload a blank tap brings is told by its stamp: only within the window, never before it")
    func blankTapWindow() {
        let tap = Self.now
        #expect(CpWidgetBlankTap.followsTap(stampedAt: tap, now: tap))
        #expect(CpWidgetBlankTap.followsTap(stampedAt: tap, now: tap.addingTimeInterval(CpWidgetBlankTap.window)))
        #expect(!CpWidgetBlankTap.followsTap(stampedAt: tap, now: tap.addingTimeInterval(CpWidgetBlankTap.window + 1)))
        #expect(!CpWidgetBlankTap.followsTap(stampedAt: tap, now: tap.addingTimeInterval(-1)), "a stamp from the future")
        #expect(!CpWidgetBlankTap.followsTap(stampedAt: nil, now: tap))
    }

    @Test("After a blank tap's kept draw the card is read again soon, so a folded-in push is never lost")
    func blankTapReadsAgainSoon() {
        let soon = Self.now.addingTimeInterval(CpWidgetBlankTap.readAgain)
        #expect(CpWidgetBlankTap.nextRead(after: Self.now, due: nil) == soon)
        #expect(CpWidgetBlankTap.nextRead(after: Self.now, due: Self.now.addingTimeInterval(900)) == soon)
        #expect(CpWidgetBlankTap.readAgain <= 60)
    }

    @Test("Tap after tap never puts the card's next read off: it stays where it was asked for, and once due it is read")
    func blankTapsNeverPutTheReadOff() {
        var due: Date? = Self.now.addingTimeInterval(900)
        var reads: [TimeInterval] = []
        for after in stride(from: 0.0, through: 90, by: 10) {
            due = CpWidgetBlankTap.nextRead(after: Self.now.addingTimeInterval(after), due: due)
            if due == nil { reads.append(after); due = Self.now.addingTimeInterval(after + 900) }   // the read asks for its own next
        }
        #expect(reads == [30, 70])   // 30 s after the first tap, then 30 s after the first one that followed that read
        #expect(CpWidgetBlankTap.nextRead(after: Self.now, due: Self.now) == nil)
        #expect(CpWidgetBlankTap.nextRead(after: Self.now, due: Self.now.addingTimeInterval(-60)) == nil)
    }

    /// Hearth Brain's card of a charge, as `CpBrainCard.actionable` makes it: its key origin names `session`, or none.
    static func brainCharge(_ s: CpState, session: Int64?) throws -> CpCardModel {
        let stop = session.flatMap { HaBrainStopTarget(snapshot: Data("{\"stopTarget\":{\"sessionId\":\($0)}}".utf8)) }
        var snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: now)
        snap.brainOrigin = CpBrainKeyOrigin(scope: "scope-a", target: nil, canStop: true, stopTarget: stop).encoded
        let origin = try #require(snap.brainOrigin)
        return try #require(CpCardModel.widget(snap, state: s, sessionKw: nil, autoSnoozeFailed: false, keyOrigin: origin,
                                               brainMode: true, now: now))
    }

    @Test("Charging with no session named yet: the widget offers Open app (QA-543)")
    func chargingWithNoSessionNamed() throws {
        let card = try Self.brainCharge(CpCardSurfaceParityTests.state("CHARGING"), session: nil)
        #expect(card.keys.map(\.title) == [cpOpenAppKeyLabel])
        for key in card.keys { #expect(Self.actsInPlaceOrSaysItOpens(key), "\(key.title) is \(key.action)") }
    }

    @Test("Charging with its session named: the widget's Stop asks in place (QA-543)")
    func chargingWithItsSessionNamed() throws {
        let st = CpCardSurfaceParityTests.self
        let card = try Self.brainCharge(st.state("CHARGING", charging: st.session), session: st.session.sessionId)
        #expect(card.keys.map(\.title) == ["Stop"])
        for key in card.keys { #expect(Self.actsInPlaceOrSaysItOpens(key), "\(key.title) is \(key.action)") }
    }

    @Test("A card without a key target draws its keys off: drawn, never a tap that opens the app")
    func keysWithoutOriginAreOff() throws {
        let card = try #require(Self.widget(CpCardSurfaceParityTests.state("ACCEPT_PENDING"), origin: ""))
        #expect(card.keys.map(\.action) == [.widgetRoute(.off, origin: ""), .widgetRoute(.off, origin: "")])
    }
}

/// F-103's source guards: the widget's configuration has no `widgetURL` and a full-bleed control
/// takes every tap that misses a key; the widget's keys are intents, a Link only for a key whose
/// words say it opens an app.
@Suite("The ChargePoint widget never opens Hearth by itself (F-103 source)")
struct CpWidgetTapSourceTests {
    static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// `source` from `start` to the next top-level `}` line (a type's end).
    static func block(_ source: String, from start: String) throws -> Substring {
        let begin = try #require(source.range(of: start))
        let end = try #require(source[begin.upperBound...].range(of: "\n}\n"))
        return source[begin.lowerBound..<end.upperBound]
    }

    /// Every ChargePoint widget view, and the Links each may hold: only keys whose words say they
    /// open an app (Open app: ChargePoint; the sign-in/setup pages; Hearth; Excluded chargers).
    static let viewLinks: [String: Set<String>] = [
        // `cpUpdateHearthLink`: "Update Hearth", by its own words (QA-105).
        // (`cpDetailsLink` is the Live Activity's: the widget's mapping never makes `.openHearth`, checked above.)
        "Shared/CpCard/CpCardView.swift": ["URL(string: \"chargepoint://\")!", "cpExcludedChargersLink", "cpBrainPageLink",
                                           "cpHearthHomeLink", "cpUpdateHearthLink", "cpDetailsLink"],
        "Shared/CpBeaconView.swift": ["URL(string: \"chargepoint://\")!", "cpBrainPageLink", "cpHearthHomeLink",
                                      "cpExcludedChargersLink", "cpUpdateHearthLink"],
        "Shared/CpConfirmStepView.swift": ["cpExcludedChargersLink"],
        "Shared/CpCard/CpWidgetEntryBody.swift": [],
    ]

    @Test("No ChargePoint widget view has a widgetURL; each Link is an explicit open-an-app key",
          arguments: Array(viewLinks.keys).sorted())
    func viewsOpenOnlyFromExplicitKeys(_ path: String) throws {
        let view = try Self.source(path)
        #expect(!view.contains(".widgetURL("), "\(path): a widgetURL opens Hearth on any tap off a key")
        let allowed = try #require(Self.viewLinks[path])
        let links = view.components(separatedBy: "Link(destination: ").dropFirst().map { tail -> String in
            var depth = 0, end = tail.startIndex
            for index in tail.indices {
                if tail[index] == "(" { depth += 1 }
                if tail[index] == ")" { if depth == 0 { end = index; break }; depth -= 1 }
            }
            return String(tail[..<end])
        }
        for link in links { #expect(allowed.contains(link), "\(path): Link to \(link)") }
    }

    @Test("The ChargePoint widget has no widgetURL, and its body sits on the blank-tap catcher")
    func noWidgetURL() throws {
        let widget = try Self.block(try Self.source("HearthWidgets/HearthWidgetBundle.swift"),
                                    from: "struct ChargePointWidget: Widget {")
        #expect(!widget.contains(".widgetURL("), "a widgetURL opens Hearth on any tap that misses a key")
        #expect(!widget.contains("Link("))
        #expect(widget.contains("CpWidgetTapCatcher"), "a tap that misses a key would open Hearth")
    }

    @Test("The blank-tap catcher is a full-bleed intent button that runs in the extension and reads nothing")
    func catcherIsAnInPlaceButton() throws {
        let catcher = try Self.block(try Self.source("Shared/CpWidgetTapCatcher.swift"),
                                     from: "struct CpWidgetTapCatcher")
        #expect(catcher.contains("Button(intent: CpWidgetBlankTapIntent())"))
        #expect(catcher.contains(".accessibilityHidden(true)"), "VoiceOver reads the card, not a blank button")
        let intent = try Self.block(try Self.source("Shared/CpWidgetTapCatcher.swift"),
                                    from: "struct CpWidgetBlankTapIntent")
        #expect(intent.contains(": AppIntent"))
        #expect(!intent.contains("LiveActivityIntent"), "it would launch the app's process for nothing")
        #expect(intent.contains("openAppWhenRun: Bool { false }"))
        #expect(!intent.contains("Refresh") && !intent.contains("CpBrain"), "a blank tap reads nothing")
    }

    @Test("The widget's routed keys: intents, a Link only for a key that says it opens an app")
    func routedKeysAreIntents() throws {
        let view = try Self.source("Shared/CpCard/CpCardView.swift")
        let routed = try #require(view.range(of: "@ViewBuilder private func routed("))
        let body = view[routed.lowerBound...]
        let end = try #require(body.range(of: "\n    }\n}\n"))
        let cases = body[..<end.lowerBound].split(separator: "\n").filter { $0.contains("case .") }
        let linkCases = cases.filter { $0.contains("Link(") }.map { String($0.split(separator: ":")[0]) }
        // Open app (ChargePoint's app) and the explicit sign-in/setup pages: by their own words.
        #expect(Set(linkCases.map { $0.trimmingCharacters(in: .whitespaces) })
            .isSubset(of: ["case .brainPage", "case .openHearth", "case .excludedChargers", "case .updateHearth"]))
        #expect(body[..<end.lowerBound].contains("case .openApp:\n            Link(destination: URL(string: \"chargepoint://\")!)"))
        for intentCase in ["case .confirm", "case .checkAgain", "case .signIn", "case .location"] {
            let line = try #require(cases.first { $0.contains(intentCase) }, "\(intentCase) missing")
            #expect(line.contains("Button(intent:"), "\(intentCase) must act in place")
        }
        #expect(body[..<end.lowerBound].contains("Button(intent: CpCommandIntent("))
    }

    @Test("The reload after a blank tap draws the kept card, before any read")
    func blankTapReloadReadsNothing() throws {
        let provider = try Self.block(try Self.source("HearthWidgets/HearthWidgetBundle.swift"), from: "struct CpProvider: TimelineProvider {")
        let timeline = try #require(provider.range(of: "func getTimeline(in context: Context"))
        let body = provider[timeline.lowerBound...]
        let spend = try #require(body.range(of: "CpWidgetBlankTapStore.spend(now: askedAt)"))
        let kept = try #require(body.range(of: "if afterBlankTap, let kept = CpCardSource.entryAfterBlankTap(now: .now)"))
        let read = try #require(body.range(of: "await CpProvider.fetchReporting()"))
        #expect(spend.lowerBound < kept.lowerBound && kept.lowerBound < read.lowerBound)
        // Its next reload is soon: a push folded into the blank tap's reload is read then.
        #expect(body[kept.lowerBound..<read.lowerBound].contains("CpWidgetBlankTap.nextRead(after: .now, due: CpWidgetBlankTapStore.nextReadAt)"))
        // Every draw notes when it asked for the next read, or a tap would hold it to an old one.
        #expect(body.components(separatedBy: "completion(Timeline(").count - 1 == 2)
        #expect(body.components(separatedBy: "CpWidgetBlankTapStore.nextReadAt = ").count - 1 == 3)
    }

    /// The text of the first `Button(intent: <intent>…) {` label in `source`, to its closing brace.
    static func buttonLabel(_ source: String, intent: String) throws -> Substring {
        let start = try #require(source.range(of: "Button(intent: \(intent)"))
        let open = try #require(source[start.upperBound...].range(of: "{"))
        var depth = 1
        var index = open.upperBound
        while depth > 0, index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" { depth -= 1 }
            index = source.index(after: index)
        }
        return source[open.upperBound..<index]
    }

    @Test("No ChargePoint widget control holds invalidatable content")
    func controlsHoldNoInvalidatableContent() throws {
        // As a label's outermost modifier it leaves WidgetKit no control; anywhere in a label it loses
        // the tap to the catcher under the card.
        let card = try Self.source("Shared/CpCard/CpCardView.swift")
        #expect(!Self.drawsWaitingLook(try Self.buttonLabel(card, intent: "CpWidgetRefreshIntent())")))
        let freshness = try Self.source("Shared/BeaconFreshness.swift")
        // The Beacon card's ↻ ring and stamp: none on ChargePoint's; the other widgets' ring keeps its own.
        #expect(freshness.contains("private var isChargePoint: Bool { kind == CpWidgetRefreshIntent.kind }"))
        #expect(Self.waitingLooks(freshness) == ["if isChargePoint { refreshRing } else { refreshRing.invalidatableContent() }"], "the Beacon card's ↻ ring")
        let step = try Self.source("Shared/CpConfirmStepView.swift")
        let keys = try #require(step.range(of: "ForEach(buttons, id: \\.title) { button in key(button) }"))
        let after = step[keys.upperBound...].prefix(80)
        #expect(!Self.drawsWaitingLook(after), "the step's keys")
    }

    /// The question fills the step down to its keys. The title is its first line, so the waiting look stays there, away
    /// from the keys, in every phase (asking, failed too). At the accessibility text sizes the title itself comes down to
    /// the keys: the look is on the line above it then (QA-401).
    @Test("The question's waiting look is on its title, at the largest text on the line above, never on what reaches the keys (QA-381, QA-401)")
    func questionWaitsOnItsTitle() throws {
        let code = try Self.source("Shared/CpConfirmStepView.swift").components(separatedBy: "\n")
            .map { $0.components(separatedBy: "//")[0] }.joined(separator: "\n")
        let start = try #require(code.range(of: "private func question(messageLines: Int) -> some View {"))
        let end = try #require(code[start.upperBound...].range(of: "\n    }\n"))
        let question = code[start.upperBound..<end.lowerBound]
        let title = try #require(question.range(of: "Text(title)"))
        let message = try #require(question.range(of: "if messageLines > 0 {"))
        #expect(question[title.upperBound..<message.lowerBound].contains(".waitingLook(!waitsAboveTitle) { CpWidgetTapCatcher() }"), "the title")
        let above = try #require(code.range(of: "private var eyebrow: some View {"))
        let line = code[above.upperBound..<start.lowerBound]
        #expect(line.contains("\n        }\n        .waitingLook(waitsAboveTitle) { CpWidgetTapCatcher() }\n    }\n"), "the line above it")
        #expect(code.contains("private var waitsAboveTitle: Bool { dynamicType.isAccessibilitySize }"))
        #expect(code.components(separatedBy: ".waitingLook").count == 3, "on one of the two, always")
        #expect(!code.contains("invalidatableContent"))
        // What ticks in the question ("Confirming… 0:12") keeps the catcher it had.
        let whole = try #require(code.range(of: ".frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)"))
        #expect(code[whole.upperBound...].prefix(80).contains(".overlay { CpWidgetTapCatcher() }"), "the question")
    }

    /// A tap on what waits or moves must reach no key: every system timer and waiting look the ChargePoint widget draws
    /// is listed here, each with the catcher over it; a new one fails until it is listed.
    @Test("What waits or moves on the ChargePoint widget lies under its catcher")
    func whatMovesIsCaught() throws {
        #expect(try Self.source("Shared/WaitingLook.swift").contains("if isOn { invalidatableContent().overlay { catcher() } } else { self }"))
        let card = try Self.source("Shared/CpCard/CpCardView.swift")
        #expect(Self.waitingLooks(card) == [".waitingLook(card.surface == .widget) { CpWidgetTapCatcher() }"], "the stamp")
        #expect(Self.timers(card) == ["Text(timerInterval: interval, countsDown: true)"])
        #expect(card.contains(".overlay { if isCountdown, card.surface == .widget { CpWidgetTapCatcher() } }"), "the countdown")
        let working = try #require(card.range(of: "if let working = card.working {"))
        let keys = try #require(card[working.upperBound...].range(of: "} else if !card.keys.isEmpty {"))
        #expect(card[working.upperBound..<keys.lowerBound].contains(".overlay { if card.surface == .widget { CpWidgetTapCatcher() } }"), "the working key")
        #expect(Self.timers(try Self.source("Shared/CpConfirmStepView.swift")).count == 1, "the step's running time, under the question's catcher")
        // The Beacon card's clock needs a site and a timed state, and every such card is the one card's.
        #expect(Self.timers(try Self.source("Shared/CpBeaconView.swift")).count == 1)
        #expect(Self.waitingLooks(try Self.source("Shared/CpBeaconView.swift")).isEmpty)
    }

    /// The lines of `source` that draw iOS's waiting look, or a system timer, without comments and indents.
    static func waitingLooks(_ source: String) -> [String] { code(source) { $0.contains(".invalidatableContent(") || $0.contains(".waitingLook") } }
    static func timers(_ source: String) -> [String] {
        code(source) { $0.contains("timerInterval:") || $0.contains("style: .timer") || $0.contains("style: .relative")
            || $0.contains("style: .offset") || $0.contains("TimelineView") }
    }
    private static func code(_ source: String, where keep: (String) -> Bool) -> [String] {
        source.components(separatedBy: "\n").map { $0.components(separatedBy: "//")[0].trimmingCharacters(in: .whitespaces) }.filter(keep)
    }

    private static func drawsWaitingLook(_ code: some StringProtocol) -> Bool {
        code.contains(".invalidatableContent(") || code.contains(".waitingLook")
    }

    @Test("The ↻ is a refresh intent that never opens the app")
    func refreshIsInPlace() throws {
        let view = try Self.source("Shared/CpCard/CpCardView.swift")
        #expect(view.contains("Button(intent: CpWidgetRefreshIntent())"))
        let intent = try Self.source("Shared/CpWidgetRefreshIntent.swift")
        #expect(intent.contains("static var openAppWhenRun: Bool { false }"))
    }
}
