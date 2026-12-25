import Foundation
import Testing
@testable import HearthKit

/// QA-469: what Try again sends after a failed temperature change, and when it sends nothing.
@Suite("Thermostat Try again sends the failed temperature once, or nothing (QA-469)")
struct ClimateRetryTests {
    static let id = "climate.room"
    static let start = Date.now

    static func json(_ mode: String = "heat", target: Double? = 70, low: Double? = nil, high: Double? = nil, fan: Bool = false) -> String {
        let set = [target.map { "\"temperature\":\($0)" }, low.map { "\"target_temp_low\":\($0)" },
                   high.map { "\"target_temp_high\":\($0)" }].compactMap { $0 }.map { $0 + "," }.joined()
        let fans = fan ? "\"fan_mode\":\"auto\",\"fan_modes\":[\"auto\",\"on\"]," : ""
        return "{\"entity_id\":\"\(id)\",\"state\":\"\(mode)\",\"attributes\":{\(set)\(fans)\"min_temp\":50,\"max_temp\":90,\"target_temp_step\":1,\"hvac_modes\":[\"off\",\"heat\",\"cool\",\"heat_cool\"]}}"
    }

    /// One home and one card: the store, what the home shows, and what was sent.
    final class Home: @unchecked Sendable {
        let store: HaStateStore
        var live: String
        var sent: [[String: Double]] = []
        var now = ClimateRetryTests.start

        init(_ live: String = ClimateRetryTests.json()) throws {
            self.live = live
            store = HaStateStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                initialConfig: HaConfig(baseUrl: "https://fixture.invalid", token: "inert", entityId: "",
                                        climateId: ClimateRetryTests.id, sensorsJson: "[]"))
            try read()
        }

        func read() throws {
            now += 1
            _ = try store.merge([ClimateRetryTests.id: HaStateReading(entityID: ClimateRetryTests.id, json: live, checkedAt: now)],
                                expectedScope: store.snapshot().scope, checkedAt: now)
        }

        /// The runtime's order: begin, live read, note, send, finish. False when the tap was refused.
        @discardableResult
        func tap(_ action: String, retryOf: String? = nil, revision: String? = nil,
                 readFails: Bool = false, sendFails: (any Error)? = nil, after: TimeInterval = 1) async throws -> Bool {
            now += after
            let before = try store.snapshot()
            guard let begun = try store.beginClimateOperation(expectedScope: before.scope,
                    expectedRevision: revision ?? before.climateRevision, entityID: ClimateRetryTests.id, action: action,
                    retryOf: retryOf, now: now)?.climateOperation else { return false }
            var failure: (any Error)?
            do {
                try await executeClimateAction(entityID: ClimateRetryTests.id, action: action,
                    retrying: retryOf == nil ? nil : begun.request, isCurrent: { true },
                    read: {
                        if readFails { throw URLError(.notConnectedToInternet) }
                        return ClimateState.fromJson(self.live)
                    },
                    willSend: { try self.store.climateOperationWillSend(expectedScope: before.scope, operationID: begun.id, command: $0, state: $1) },
                    send: { self.sent.append($0.temperatures); if let sendFails { throw sendFails } })
            } catch { failure = error }
            _ = try store.finishClimateOperation(expectedScope: before.scope, operationID: begun.id,
                error: failure.map(friendlyError), refused: failure.map(climateWasRefused) == true, now: now)
            return true
        }

        var card: ThermostatSnapshot { get throws { thermostatEnvelope(try store.snapshot(), now: now).snapshot } }
        var failedID: String { get throws { try #require(try store.snapshot().climateOperation).id } }
    }

    static let refusal = HaError("Home Assistant replied 400", code: 400)

    @Test("A refused change offers it by its temperature, and Try again sends that same one, once per tap")
    func sendsTheSameOnce() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        try home.read()
        let card = try home.card, failed = try home.failedID, drawn = try home.store.snapshot().climateRevision
        #expect(card.commandFeedback == "Didn't change")
        #expect(card.commandKey == .tryAgain(operationID: failed, action: "heatUp", spoken: "Try again, set heat to 71°"))
        #expect(card.commandFailureSpoken == "Didn't change. Home Assistant replied 400")
        #expect(try await home.tap("heatUp", retryOf: failed, revision: drawn))
        #expect(home.sent == [["temperature": 71], ["temperature": 71]])
        // The second tap of a double tap comes from the same drawing.
        #expect(try await home.tap("heatUp", retryOf: failed, revision: drawn) == false)
        #expect(home.sent.count == 2)
        #expect(try home.store.snapshot().climateOperation == nil)
    }

    @Test("Try again refused once more is offered again, never sent by itself")
    func refusedTwice() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        try await home.tap("heatUp", retryOf: home.failedID, sendFails: Self.refusal)
        try home.read()
        #expect(home.sent.count == 2)
        guard case .tryAgain(_, _, "Try again, set heat to 71°")? = try home.card.commandKey else {
            Issue.record("no Try again: \(String(describing: try home.card.commandKey))"); return
        }
    }

    @Test("Nothing is sent when the home already has it, or it was changed since; the card shows the new reading",
          arguments: [json(target: 71), json(target: 65), json("cool", target: 70), json("off", target: nil)])
    func nothingLeftToSend(live: String) async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        home.live = live
        #expect(try await home.tap("heatUp", retryOf: home.failedID))
        #expect(home.sent.count == 1)
        try home.read()
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
    }

    @Test("A later reading that shows another temperature ends the failure by itself")
    func aLaterReadingEndsIt() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        home.live = Self.json(target: 66)
        try home.read()
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
    }

    @Test("The first reading is live, so the change that failed is the one that was sent, not the one on the old card")
    func theLiveChangeIsKept() async throws {
        let home = try Home()
        home.live = Self.json(target: 74)
        try await home.tap("heatUp", sendFails: Self.refusal)
        // The card still has its older reading of 70: that is no change since.
        #expect(try home.card.commandKey == .tryAgain(operationID: home.failedID, action: "heatUp", spoken: "Try again, set heat to 75°"))
        try await home.tap("heatUp", retryOf: home.failedID)
        #expect(home.sent == [["temperature": 75], ["temperature": 75]])
    }

    @Test("Home Assistant couldn't be read: nothing was sent, so what the card showed is offered")
    func readFailed() async throws {
        let home = try Home()
        try await home.tap("heatUp", readFails: true)
        #expect(home.sent.isEmpty)
        #expect(try home.card.commandKey == .tryAgain(operationID: home.failedID, action: "heatUp", spoken: "Try again, set heat to 71°"))
        try await home.tap("heatUp", retryOf: home.failedID)
        #expect(home.sent == [["temperature": 71]])
    }

    @Test("Auto sends both ends again, and one end changed since stops it")
    func auto() async throws {
        let home = try Home(Self.json("heat_cool", target: nil, low: 68, high: 74))
        try await home.tap("rangeUp", sendFails: Self.refusal)
        #expect(try home.card.commandKey == .tryAgain(operationID: home.failedID, action: "rangeUp", spoken: "Try again, set Auto to 69° to 75°"))
        home.live = Self.json("heat_cool", target: nil, low: 68, high: 76)
        try await home.tap("rangeUp", retryOf: home.failedID)
        #expect(home.sent == [["target_temp_low": 69, "target_temp_high": 75]])
    }

    @Test("It may have been sent: only Check again, and a Try again is refused",
          arguments: [HaError("Home Assistant unavailable", code: 500), HaError("Not sent", code: 401), URLError(.timedOut),
                      URLError(.networkConnectionLost)] as [any Error])
    func mayHaveArrived(error: any Error) async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: error)
        try home.read()
        #expect(try home.card.commandKey == .checkAgain)
        #expect(try home.card.commandFeedback == "No answer from the thermostat")
        #expect(try await home.tap("heatUp", retryOf: home.failedID) == false)
        #expect(home.sent.count == 1)
        // It arrived late: the next reading shows it.
        home.live = Self.json(target: 71)
        try home.read()
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
    }

    @Test("Home Assistant's own 4xx is a definite no; 429 too", arguments: [400, 403, 404, 429])
    func refused(code: Int) { #expect(climateWasRefused(HaError("no", code: code))) }

    @Test("Stopped by iOS: after the send it may have arrived, before it it was never sent", arguments: [true, false])
    func interrupted(sent: Bool) throws {
        let home = try Home(), before = try home.store.snapshot()
        let begun = try #require(try home.store.beginClimateOperation(expectedScope: before.scope,
            expectedRevision: before.climateRevision, entityID: Self.id, action: "heatUp", now: home.now)?.climateOperation)
        if sent {
            let state = try #require(ClimateState.fromJson(home.live))
            let command = try #require(climateCommand(state, entityID: Self.id, action: "heatUp"))
            #expect(try home.store.climateOperationWillSend(expectedScope: before.scope, operationID: begun.id, command: command, state: state))
        }
        let expired = try #require(try home.store.expireClimateOperation(now: home.now + 91).climateOperation)
        #expect((expired.key == .checkAgain) == sent)
    }

    @Test("A failure saved by an older Hearth is never sent again; a mode has no temperature to send")
    func withoutARequest() throws {
        let old = Data(#"{"id":"a","entityID":"climate.room","action":"heatUp","startedAt":0,"error":"no"}"#.utf8)
        #expect(try JSONDecoder().decode(ClimateOperation.self, from: old).key == .checkAgain)
        #expect(ClimateOperation(entityID: Self.id, action: "mode", startedAt: Self.start, error: "no", mayHaveArrived: false).key == nil)
    }

    @Test("At the largest text sizes the card says which of the two it was")
    func focusedCard() async throws {
        for (error, title) in [(Self.refusal, "Didn't change"), (HaError("Home Assistant unavailable", code: 500), "No answer")] {
            let home = try Home()
            try await home.tap("heatUp", sendFails: error)
            #expect(thermostatFocusedContent(thermostatPresentation(try home.store.snapshot()), accessibility: true).recoveryTitle == title)
        }
    }

    // MARK: - How a failure ends (a1d5375's reading of 7c14f0cb)

    @Test("Neither message outlives its time, with the thermostat unchanged", arguments: [400, 500])
    func aFailureEnds(code: Int) async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: HaError("no", code: code))
        try home.read()
        #expect(try home.card.commandKey != nil)
        home.now += 400
        _ = try home.store.expireClimateOperation(now: home.now)
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
    }

    @Test("A Try again drawn long ago sends nothing, refused by the store itself")
    func anOldTryAgainIsRefused() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        let failed = try home.failedID
        home.now += 400
        #expect(try await home.tap("heatUp", retryOf: failed) == false)
        #expect(home.sent.count == 1)
    }

    @Test("A failure that ended doesn't come back when the old temperature does")
    func anEndedFailureStaysEnded() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        let failed = try home.failedID
        home.live = Self.json(target: 66)
        try home.read()
        home.live = Self.json(target: 70)
        try home.read()
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
        #expect(try await home.tap("heatUp", retryOf: failed) == false)
        #expect(home.sent.count == 1)
    }

    @Test("A failed mode, fan or Resume promises no Try again it has no key for", arguments: ["mode", "fan", "resume"])
    func otherChanges(action: String) throws {
        let failed = ClimateOperation(entityID: Self.id, action: action, startedAt: Self.start, error: "no", mayHaveArrived: false)
        let card = climateApplyingOperation(.compactSample, failed)
        #expect(card.commandFeedback == "Didn't change")
        #expect(card.commandKey == nil)
    }

    @Test("The row takes its keys' places from the snapshot, and Check again tells the store it was asked")
    func drawnFromTheSnapshot() throws {
        #expect(try WidgetNoOpenSourceTests.source("Shared/ThermostatBeaconView.swift").contains("ForEach(snap.controlSlots, id: \\.self)"))
        #expect(try WidgetNoOpenSourceTests.source("Shared/WidgetRefreshIntent.swift").contains("noteClimateCheck("))
    }

    @Test("Check again that shows the old temperature ends No answer; a reading nobody asked for doesn't")
    func checkAgainAnswers() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: URLError(.timedOut))
        try home.read()
        #expect(try home.card.commandKey == .checkAgain)
        try home.store.noteClimateCheck(expectedScope: home.store.snapshot().scope, now: home.now)
        try home.read()
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
    }

    @Test("Check again leaves Didn't change alone: that answer is known")
    func checkAgainKeepsTryAgain() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        try home.store.noteClimateCheck(expectedScope: home.store.snapshot().scope, now: home.now)
        try home.read()
        #expect(try home.card.commandFeedback == "Didn't change")
    }

    @Test("Where Try again stood, no key that sends a command follows", arguments: [true, false], [true, false])
    func noCommandUnderTheFinger(fan: Bool, resume: Bool) throws {
        var card = ThermostatSnapshot.compactSample
        card.hasFanControl = fan; card.hasResumeControl = resume
        let after = card.controlSlots
        for key in [ClimateCommandKey.checkAgain, .tryAgain(operationID: "a", action: "heatUp", spoken: "")] {
            card.commandKey = key
            let failed = card.controlSlots
            #expect(failed.count == after.count && failed.contains(.resume) == resume)
            #expect(after[try #require(failed.firstIndex(of: .failure))] != .resume)
        }
        card.commandKey = nil
        #expect(!card.controlSlots.contains(.failure))
    }

    @Test("A mode that may have been set says No answer, and the reading that shows it ends that")
    func modeMayHaveArrived() async throws {
        let home = try Home(), before = try home.store.snapshot()
        let begun = try #require(try home.store.beginClimateOperation(expectedScope: before.scope,
            expectedRevision: before.climateRevision, entityID: Self.id, action: "mode", now: home.now)?.climateOperation)
        let state = try #require(ClimateState.fromJson(home.live))
        let command = try #require(climateCommand(state, entityID: Self.id, action: "mode", option: "cool"))
        #expect(try home.store.climateOperationWillSend(expectedScope: before.scope, operationID: begun.id, command: command, state: state))
        _ = try home.store.finishClimateOperation(expectedScope: before.scope, operationID: begun.id, error: "no", now: home.now)
        #expect(try home.card.commandKey == .checkAgain)
        home.live = Self.json("cool", target: 70)
        try home.read()
        #expect(try home.card.commandKey == nil && home.card.commandFeedback == nil)
    }

    @Test("The time is the other cards' own, and the card drawn then has the readings without the words")
    func theCardAfterwards() async throws {
        #expect(climateFailureShownFor == tileRunEndingShownFor)
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        let envelope = thermostatEnvelope(try home.store.snapshot(), now: home.now)
        #expect(envelope.evidence.operation?.failureEnds == home.now + climateFailureShownFor)
        let later = envelope.withoutFailure(now: home.now).snapshot
        #expect(later.commandFeedback == nil && later.commandKey == nil && later.commandError == nil)
        #expect(later.roomTemp == envelope.snapshot.roomTemp)
    }

    @Test("The words go and the choices close at their own times, whichever comes first",
          arguments: [(nil, nil, ["now"]), (nil, 300, ["now failure", "300"]), (60, nil, ["now choices", "60"]),
                      (60, 300, ["now choices failure", "60 failure", "300"]),
                      (60, 20, ["now choices failure", "20 choices", "60"]), (60, 60, ["now choices failure", "60"]),
                      (nil, 0, ["now"]), (nil, -5, ["now"]), (60, -5, ["now choices", "60"])]
                     as [(Double?, Double?, [String])])
    func drawings(choicesEnd: Double?, failureEnds: Double?, expected: [String]) throws {
        let now = Self.start
        let drawn = thermostatDrawings(now: now, choicesEnd: choicesEnd.map { now + $0 }, failureEnds: failureEnds.map { now + $0 })
        #expect(drawn.map { drawing in
            (drawing.date.map { "\(Int($0.timeIntervalSince(now).rounded()))" } ?? "now")
                + (drawing.showsChoices ? " choices" : "") + (drawing.showsFailure ? " failure" : "")
        } == expected)
        #expect(try WidgetNoOpenSourceTests.source("HearthWidgets/HearthWidgetBundle.swift").contains("thermostatDrawings(now: now,"))
    }

    // MARK: - Quick taps on the key's place (the lead's limit)

    @Test("Try again, Fan / Mode and their choices ask the store about the tap before, and a drawing is noted")
    func quickTapsAreAsked() throws {
        let retry = try WidgetNoOpenSourceTests.source("Shared/ClimateIntents.swift")
        let picker = try WidgetNoOpenSourceTests.source("Shared/ClimateInlineIntents.swift")
        #expect(retry.contains("climateKeyTapped("))
        // Check again on the failure's own key too, before the card's origin is checked; the header's key doesn't.
        let refresh = try WidgetNoOpenSourceTests.source("Shared/WidgetRefreshIntent.swift")
        let noted = try #require(refresh.range(of: "if isFailureKey {")), origin = try #require(refresh.range(of: "origin.matches(context)"))
        #expect(noted.lowerBound < origin.lowerBound)
        #expect(try WidgetNoOpenSourceTests.source("Shared/ThermostatBeaconView.swift").contains("isFailureKey: true"))
        #expect(try !WidgetNoOpenSourceTests.source("Shared/BeaconFreshness.swift").contains("isFailureKey"))
        #expect(picker.contains(".opening(kind, at: tapped)") && picker.contains("climateKeyTap?.isTooSoon(at: tapped)"))
        #expect(try WidgetNoOpenSourceTests.source("HearthWidgets/HearthWidgetBundle.swift").contains("noteThermostatDrawn("))
    }

    /// The place of the failed change's key on the medium card, under one finger. It does what the intents do, in their order.
    final class Place {
        let home: Home, start: Date, slot: Int
        var drawn: ThermostatSnapshot, choices = false, drawnChoices = false
        var opened: [String] = [], picked = 0

        init(_ home: Home) throws {
            self.home = home; start = home.now; drawn = try home.card
            slot = try #require(drawn.controlSlots.firstIndex(of: .failure))
        }

        func draw(_ at: TimeInterval) throws {
            home.now = start + at; drawn = try home.card; drawnChoices = choices
            try home.store.noteThermostatDrawn(drawn, now: home.now)
        }

        func touch(_ at: TimeInterval, sendFails: (any Error)? = nil) async throws {
            home.now = start + at
            let context = try home.store.snapshot()
            if drawnChoices {
                if context.climateKeyTap?.isTooSoon(at: home.now) != true { picked += 1; choices = false }
                return
            }
            switch drawn.controlSlots[slot] {
            case .failure:
                switch drawn.commandKey {
                case .tryAgain(let id, let action, _):
                    guard try home.store.climateKeyTapped(now: home.now) else { return }
                    try await home.tap(action, retryOf: id, revision: drawn.climateRevision, sendFails: sendFails, after: 0)
                case .checkAgain:
                    _ = try home.store.climateKeyTapped(now: home.now)
                    try home.store.noteClimateCheck(expectedScope: context.scope, now: home.now)
                case nil: Issue.record("no key")
                }
            case .fan: try open("fan", context)
            case .mode: try open("mode", context)
            case .resume: Issue.record("Resume under the finger")
            }
        }

        private func open(_ kind: String, _ context: HaStoreSnapshot) throws {
            let after = context.climateKeyTap?.opening(kind, at: home.now) ?? .opens
            guard after != .nothing else { return }
            if after == .opensQuietly { #expect(try home.store.climateKeyTapped(now: home.now)) }
            opened.append(kind); choices = true
        }
    }

    @Test("Three taps 0.3 s apart are one set_temperature and nothing else; a tap after 2 s opens Fan or Mode",
          arguments: [true, false], [0.05, 0.25])
    func quickTaps(fan: Bool, redraw: Double) async throws {
        let home = try Home(Self.json(fan: fan))
        try await home.tap("heatUp", sendFails: Self.refusal)
        let place = try Place(home)
        for tap in [0, 0.3, 0.6] { try await place.touch(tap); try place.draw(tap + redraw) }
        #expect(home.sent == [["temperature": 71], ["temperature": 71]])
        #expect(place.opened.isEmpty && place.picked == 0)
        try await place.touch(2.3)
        #expect(place.opened == [fan ? "fan" : "mode"])
        // It may still have been one of the quick taps, so its choices wait as well, then they work.
        try place.draw(2.5)
        try await place.touch(2.8)
        #expect(place.picked == 0)
        try await place.touch(4.1)
        #expect(place.picked == 1)
    }

    @Test("The time counts from the redraw when that comes later, and another redraw doesn't start it again")
    func slowRedraw() async throws {
        let home = try Home(Self.json(fan: true))
        try await home.tap("heatUp", sendFails: Self.refusal)
        let place = try Place(home)
        try await place.touch(0)
        try place.draw(4)
        try await place.touch(4.3)
        try place.draw(5)
        try await place.touch(5.4)
        #expect(place.opened.isEmpty)
        try await place.touch(5.6)
        #expect(place.opened == ["fan"])
    }

    @Test("Refused again: the quick taps don't send it a third time")
    func quickTapsRefusedAgain() async throws {
        let home = try Home()
        try await home.tap("heatUp", sendFails: Self.refusal)
        let place = try Place(home)
        for tap in [0, 0.3, 0.6] { try await place.touch(tap, sendFails: Self.refusal); try place.draw(tap + 0.1) }
        #expect(home.sent.count == 2)
        try await place.touch(2)
        #expect(home.sent.count == 3)
    }

    @Test("Check again answered under the finger: the next quick taps open and pick nothing", arguments: [true, false])
    func quickTapsOnCheckAgain(fan: Bool) async throws {
        let home = try Home(Self.json(fan: fan))
        try await home.tap("heatUp", sendFails: URLError(.timedOut))
        let place = try Place(home)
        try await place.touch(0)
        home.now += 0.1
        _ = try home.store.merge([Self.id: HaStateReading(entityID: Self.id, json: home.live, checkedAt: home.now)],
                                 expectedScope: home.store.snapshot().scope, checkedAt: home.now)
        try place.draw(0.2)
        for tap in [0.3, 0.6] { try await place.touch(tap); try place.draw(tap + 0.1) }
        #expect(home.sent.count == 1 && place.opened.isEmpty && place.picked == 0)
    }

    @Test("Try again or Check again on an old drawing does nothing, and still guards what comes in its place",
          arguments: [400, 500], [true, false])
    func quickTapsOnAnOldDrawing(code: Int, fan: Bool) async throws {
        let home = try Home(Self.json(fan: fan))
        try await home.tap("heatUp", sendFails: HaError("no", code: code))
        let place = try Place(home)
        #expect((place.drawn.commandKey == .checkAgain) == (code == 500))
        home.live = Self.json(target: 66, fan: fan)
        try home.read()
        for tap in [2, 2.3, 2.6] { try await place.touch(tap); try place.draw(tap + 0.1) }
        #expect(home.sent.count == 1 && place.opened.isEmpty && place.picked == 0)
    }

    @Test("After the header's refresh Fan opens at once, with a failure on the card before it or without", arguments: [true, false])
    func headerRefresh(failed: Bool) async throws {
        let home = try Home(Self.json(fan: true))
        if failed { try await home.tap("heatUp", sendFails: URLError(.timedOut)) }
        try home.store.noteClimateCheck(expectedScope: home.store.snapshot().scope, now: home.now)
        try home.read()
        let card = try home.card
        try home.store.noteThermostatDrawn(card, now: home.now)
        #expect(card.commandKey == nil && card.controlSlots.contains(.fan))
        #expect((try home.store.snapshot().climateKeyTap?.opening("fan", at: home.now + 0.5) ?? .opens) == .opens)
    }

    @Test("The other key is free, and a clock set back blocks nothing")
    func whatIsNotGuarded() {
        let tap = ClimateKeyTap(place: "fan", tappedAt: Self.start)
        #expect(tap.opening("mode", at: Self.start + 0.3) == .opens)
        #expect(tap.opening("fan", at: Self.start + 0.3) == .nothing)
        #expect(tap.opening("fan", at: Self.start - 60) == .opens)
        #expect(tap.opening("fan", at: Self.start + 3) == .opens)
    }
}
