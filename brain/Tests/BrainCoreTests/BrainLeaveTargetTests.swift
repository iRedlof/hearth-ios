import Foundation
import HearthCore
import HummingbirdTesting
import Testing
@testable import BrainCore

/// QA-183: a Leave names what was on screen (the snapshot's `target`), so one from an old card never
/// gives up an offer the owner has not seen. Contract: qa183-leave-target-contract-2026-12-22.md.
@Suite struct BrainLeaveTargetTests {
    static let ids: [Int64] = [13_104_611, 16_235_001]
    static let charger: Int64 = 16_235_001

    static func shown(_ phase: String, stations: [Int64]? = ids, charger: TargetPart<Int64> = .absent,
                      port: TargetPart<Int> = .absent, start: TargetPart<Int64> = .absent) -> CommandTarget {
        CommandTarget(phase: phase, stationIds: stations, deviceId: charger, port: port, startMs: start)
    }

    static func offered(_ phase: String = "ACCEPT_PENDING", _ id: Int64 = charger, port: Int = 1,
                        start: Int64 = 1000) -> CommandTarget {
        shown(phase, charger: .value(id), port: .value(port), start: .value(start))
    }

    static func now(_ phase: String, stations: [Int64] = ids, charger: Int64? = nil, port: Int? = nil,
                    start: Int64? = nil) -> CpObservedIdentity {
        let parts: [String: Any?] = ["phase": phase, "stationIDs": stations, "token": "T", "deviceID": charger, "port": port,
                                     "startMs": start]
        // `try!`: a fixture of this file's own.
        return try! JSONDecoder().decode(CpObservedIdentity.self,
                                         from: JSONSerialization.data(withJSONObject: parts.compactMapValues { $0 }))
    }

    static func nowOffered(_ phase: String = "ACCEPT_PENDING", _ id: Int64 = charger, port: Int = 1,
                           start: Int64 = 1000) -> CpObservedIdentity {
        now(phase, charger: id, port: port, start: start)
    }

    static let waiting = ["WAITING", "PENDING", "PASS"]
    static let taken = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"]

    // MARK: - The contract's table (section 4)

    @Test func waitingThatBecameAnOfferOrAHoldIsRefused() {
        for old in Self.waiting {
            for new in Self.taken {
                #expect(!Self.shown(old).allowsLeave(of: Self.nowOffered(new)), "\(old) → \(new)")
            }
        }
    }

    @Test func anotherPlaceIsRefusedAndAnUnknownOneIsNot() {
        for old in Self.waiting {
            for new in Self.waiting {
                #expect(Self.shown(old).allowsLeave(of: Self.now(new)), "\(old) → \(new)")
                #expect(Self.shown(old).allowsLeave(of: Self.now(new, stations: Self.ids.reversed())), "another order")
                #expect(!Self.shown(old).allowsLeave(of: Self.now(new, stations: [77])), "another entry")
                #expect(!Self.shown(old).allowsLeave(of: Self.now(new, stations: Self.ids + [77])))
                #expect(Self.shown(old, stations: nil).allowsLeave(of: Self.now(new)), "none named by the phone")
                #expect(Self.shown(old, stations: []).allowsLeave(of: Self.now(new)))
                #expect(Self.shown(old).allowsLeave(of: Self.now(new, stations: [])), "none named by ChargePoint")
            }
        }
        #expect(Self.shown("PASS", start: .value(5)).allowsLeave(of: Self.now("PASS", start: 9)), "a new snooze time")
        #expect(Self.shown("WAITING").allowsLeave(of: Self.now("PENDING", charger: 3)), "a charger, but no offer of it")
    }

    @Test func anotherOfferOrChargerIsRefused() {
        for old in Self.taken {
            #expect(Self.offered(old).allowsLeave(of: Self.nowOffered(old)), "\(old), the same")
            #expect(!Self.offered(old).allowsLeave(of: Self.nowOffered(old, 99)), "\(old), another charger")
            #expect(!Self.offered(old).allowsLeave(of: Self.nowOffered(old, port: 2)), "\(old), another port")
            #expect(!Self.offered(old).allowsLeave(of: Self.nowOffered(old, start: 2000)), "\(old), another offer of it")
        }
        #expect(!Self.offered().allowsLeave(of: Self.nowOffered("PENDING_PLUG_IN", 99)))
        #expect(!Self.offered("PENDING_PLUG_IN").allowsLeave(of: Self.nowOffered()), "held, then offered again")
        #expect(!Self.shown("ACCEPT_PENDING").allowsLeave(of: Self.nowOffered()), "it named no charger")
        #expect(Self.shown("ACCEPT_PENDING", charger: .unchecked, port: .unchecked, start: .unchecked)
            .allowsLeave(of: Self.nowOffered()), "a part left out is not checked")
    }

    /// An offer or a hold that names no charger is told apart by its stations (QA-212).
    @Test(arguments: [("ACCEPT_PENDING", "ACCEPT_PENDING"), ("PENDING_PLUG_IN", "PENDING_PLUG_IN"),
                      ("ACCEPT_PENDING", "PENDING_PLUG_IN")])
    func namelessOffersAreComparedByStation(shown phase: String, now current: String) {
        let there = Self.now(current, stations: [555])
        #expect(!Self.shown(phase).allowsLeave(of: there), "another place's")
        #expect(!Self.shown(phase, charger: .unchecked).allowsLeave(of: there))
        #expect(Self.shown(phase).allowsLeave(of: Self.now(current)), "the same")
        #expect(Self.shown(phase, stations: nil).allowsLeave(of: there), "no station named: nothing to compare")
    }

    @Test func theSameChargerHeldSinceIsTheSameEntry() {
        for new in ["PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"] {
            #expect(Self.offered().allowsLeave(of: Self.nowOffered(new, start: 2000)), "accepted meanwhile")
        }
        #expect(Self.offered("PENDING_PLUG_IN").allowsLeave(of: Self.nowOffered("DIB_PENDING_PLUG_IN", start: 2000)))
    }

    @Test func anOfferThatIsWaitingAgainGoesThroughOnTheSameStations() {
        for old in Self.taken {
            for new in Self.waiting {
                #expect(Self.offered(old).allowsLeave(of: Self.now(new)), "\(old) → \(new)")
                #expect(!Self.offered(old).allowsLeave(of: Self.now(new, stations: [77])))
            }
        }
    }

    /// Any other state: an offer or a hold not shown is refused, the rest is left to today's rules.
    @Test func anyOtherStateIsAsToday() {
        for other in ["DIB_PLUG_OUT", "CHARGING_FAULT", "PENDING_PLUG_OUT", "OVER_STAYED", "BLOCKED", "NOT_QUEUED"] {
            #expect(Self.shown("WAITING").allowsLeave(of: Self.now(other)), "now \(other)")
            #expect(Self.offered().allowsLeave(of: Self.now(other)), "now \(other)")
            #expect(Self.shown(other).allowsLeave(of: Self.now("WAITING")), "shown \(other)")
            #expect(!Self.shown(other).allowsLeave(of: Self.nowOffered()), "shown \(other), now an offer")
        }
    }

    // MARK: - What reaches ChargePoint

    static func acting(_ status: String) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make()
        h.stub.confirmActions()
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        h.stub.setDefault(.userStatus, .http(200, body: status))
        return h
    }

    static func leave(_ h: RuntimeHarness, _ target: CommandTarget?, id: UUID = UUID()) async throws -> RequestRow {
        let command = BrainCommand(requestId: id, source: .iphone, kind: .leave, target: target)
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runCommand(command)
        return try await h.row(id)
    }

    static func offerNow() -> String { StubAutoBodies.offer(now: t0, secondsLeft: 900) }

    @Test func aLeaveFromAWaitingCardNeverGivesUpAnOffer() async throws {
        let h = try await Self.acting(Self.offerNow())
        defer { h.cleanup() }
        let reads = h.stub.count(.userStatus)
        let row = try await Self.leave(h, Self.shown("WAITING", stations: nil))
        #expect(row.outcome == "failed" && row.note == ActionNotes.offerChanged)
        #expect(h.stub.actionRequests.isEmpty, "nothing sent")
        #expect(h.stub.count(.userStatus) == reads + 1, "the one read Leave always makes")
    }

    /// Leave's own looser rule is the one asked, not the accept's: the offer shown is over, and it is left.
    @Test func aLeaveFromAnOfferCardThatIsWaitingAgainGoesThrough() async throws {
        let h = try await Self.acting(StubActionBodies.waiting)
        defer { h.cleanup() }
        let row = try await Self.leave(h, Self.shown("ACCEPT_PENDING", stations: [13_104_611], charger: .value(Self.charger),
                                                     port: .value(1), start: .value(1000)))
        #expect(row.outcome == "finished" && row.note == "Left the waitlist")
        #expect(h.stub.count(.leave) == 1)
    }

    /// The same calls with a target that still holds as with none (0.3.41's Leave).
    @Test func aTargetAddsNoCall() async throws {
        var calls: [[StubChargePoint.Kind]] = []
        let same = CommandTarget(phase: "WAITING", stationIds: [13_104_611])
        for target in [nil, same] as [CommandTarget?] {
            let h = try await Self.acting(StubActionBodies.waiting)
            defer { h.cleanup() }
            let before = h.stub.requests.count
            let row = try await Self.leave(h, target)
            #expect(row.outcome == "finished" && row.note == "Left the waitlist")
            calls.append(h.stub.requests.dropFirst(before).map(\.kind))
        }
        #expect(calls[0] == calls[1] && calls[0].filter { $0 == .leave }.count == 1)
    }

    @Test func withNoTargetAnOfferIsLeftAsToday() async throws {
        let h = try await Self.acting(Self.offerNow())
        defer { h.cleanup() }
        #expect(try await Self.leave(h, nil).outcome == "finished")
        #expect(h.stub.count(.leave) == 1)
    }

    /// The session lapsed mid-way: the read after the new sign-in is compared too.
    @Test func anOfferThatCameDuringASignInIsNotLeft() async throws {
        let h = try await Self.acting(StubActionBodies.waiting)
        defer { h.cleanup() }
        // An older session: a brand-new one refused is not signed in again.
        h.clock.advance(ReadPolicy.freshSession + 60)
        h.stub.script(.leave, [.http(401, body: "{}")])
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting), .http(200, body: Self.offerNow())])
        let row = try await Self.leave(h, CommandTarget(phase: "WAITING", stationIds: [13_104_611]))
        #expect(row.outcome == "failed" && row.note == ActionNotes.offerChanged)
        #expect(h.stub.count(.leave) == 1, "only the one ChargePoint refused with a 401")
    }

    // MARK: - The view after a refusal (QA-212)

    /// The brain shows Waiting, the check finds an offer: refused, and the view shows the offer at once,
    /// with no request more than the check itself, and the next read when it was due anyway.
    @Test(arguments: [BrainCommandKind.leave, .accept]) func aRefusalShowsWhatItsCheckRead(kind: BrainCommandKind) async throws {
        let h = try await Self.waitingThenOffered()
        defer { h.cleanup() }
        #expect(await h.runtime.spot?.state == "WAITING")
        let before = h.stub.requests.count, next = await h.runtime.schedule?.nextMap
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: kind, target: Self.shown("WAITING", stations: nil))
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runCommand(command)
        let row = try await h.row(command.requestId)
        #expect(row.outcome == "failed" && row.note == ActionNotes.offerChanged)
        #expect(await h.runtime.spot?.state == "ACCEPT_PENDING")
        let shown = await h.runtime.snapshot(client: .iphone)
        #expect(shown.target?.phase == "ACCEPT_PENDING" && shown.phone?.state.waitlist != .notQueued)
        #expect(h.stub.requests.dropFirst(before).map(\.kind) == [.userStatus], "the check's own read, and no other")
        #expect(await h.runtime.schedule?.nextMap == next, "the next read is not moved")
        #expect(await h.runtime.auto.pending == nil, "Auto acts on its own readings, when it did before")
    }

    /// What the new card shows can be acted on: a second Leave, naming the offer, goes through.
    @Test func theCardAfterARefusalCanBeLeft() async throws {
        let h = try await Self.waitingThenOffered()
        defer { h.cleanup() }
        #expect(try await Self.leave(h, Self.shown("WAITING", stations: nil)).outcome == "failed")
        let target = try #require(await h.runtime.currentTarget())
        let again = CommandTarget(phase: target.phase, stationIds: target.stationIds, deviceId: target.deviceId,
                                  port: target.port, startMs: target.startMs)
        #expect(try await Self.leave(h, again).outcome == "finished")
        #expect(h.stub.count(.leave) == 1)
    }

    /// No entry left at all: refused as before, and the view says so at once.
    @Test func aRefusalForNoEntryShowsNone() async throws {
        let h = try await Self.waitingThenOffered()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let row = try await Self.leave(h, Self.shown("OTHER", stations: nil))
        #expect(row.outcome == "failed" && row.note == ActionNotes.notOpen(.leave))
        #expect(await h.runtime.spot == nil)
    }

    /// The place in line, which the check doesn't read, is read at the next reading, not 5 min later.
    @Test func thePlaceIsReadAtTheNextReadingAfterARefusal() async throws {
        let h = try await Self.waitingThenOffered()
        defer { h.cleanup() }
        _ = try await Self.leave(h, Self.shown("WAITING", stations: nil))
        let places = h.stub.count(.inlineStatus)
        await h.runFor(90)
        #expect(h.stub.count(.inlineStatus) == places + 1)
    }

    /// Auto's own refused act changes nothing before Auto's next reading, as before.
    @Test func autosRefusalLeavesTheViewToItsNextReading() async throws {
        let h = try await Self.waitingThenOffered()
        defer { h.cleanup() }
        let command = BrainCommand(requestId: UUID(), source: .auto, kind: .accept, target: Self.shown("WAITING", stations: nil))
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runCommand(command)
        #expect(await h.runtime.spot?.state == "WAITING")
    }

    /// The widget hears of it once, not once for the result and once for the view.
    @Test func aRefusalPushesTheWidgetOnce() async throws {
        let h = try await Self.waitingThenOffered(phone: PushFixtures.device(widget: PushFixtures.widget))
        defer { h.cleanup() }
        #expect(await h.runtime.widgetMoment?.waitlist == "WAITING", "the phone's widget has the view before the refusal")
        // As the push loop does: what the result queued is sent before the command's act ends.
        await h.runtime.setAfterFinishHook { [pushes = h.runtime.pushes] _ in await pushes.drain() }
        let before = await BrainWidgetPushTests.widgetPushes(h)
        _ = try await Self.leave(h, Self.shown("WAITING", stations: nil))
        #expect(await h.runtime.widgetMoment?.waitlist == "ACCEPT_PENDING")
        let after = await BrainWidgetPushTests.widgetPushes(h)
        #expect(after == before + 1)
    }

    /// The snoozes left, which the check doesn't read either, come with the next reading.
    @Test func theSnoozesLeftAreReadAtTheNextReadingAfterARefusal() async throws {
        let h = try await Self.waitingThenOffered()
        defer { h.cleanup() }
        _ = try await Self.leave(h, Self.shown("WAITING", stations: nil))
        #expect(h.stub.count(.snoozeDetail) == 0)
        await h.runFor(ReadPolicy.mapEvery + 30)
        #expect(h.stub.count(.snoozeDetail) == 1)
    }

    /// The brain has read Waiting; ChargePoint has made an offer since.
    static func waitingThenOffered(phone: PushDevice? = nil) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make()
        h.stub.confirmActions()
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        if let phone { try await h.setUpPushes([phone]) }
        h.stub.setDefault(.userStatus, .http(200, body: offerNow()))
        return h
    }

    // MARK: - On the wire

    typealias Body = [String: Any]
    static func body(_ id: UUID, _ target: Any?) -> Body {
        var body: Body = ["command": "leave", "source": "iphone", "requestId": id.uuidString.lowercased()]
        body["target"] = target
        return body
    }

    static func post(_ h: APIHarness, _ body: Body) async throws -> (Int, String) {
        let buffer = jsonBody(body)
        return try await h.test { client in
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(), body: buffer) {
                (Int($0.status.code), $0.text)
            }
        }
    }

    static func api(_ status: String) async throws -> APIHarness {
        let h = try await APIHarness.make()
        h.runtime.stub.confirmActions()
        await h.runtime.runtime.tick()
        try await h.runtime.runtime.setWatchOnly(false)
        h.runtime.stub.setDefault(.userStatus, .http(200, body: status))
        return h
    }

    static func ended(_ h: APIHarness, _ id: UUID) async throws -> RequestRow {
        let (store, runtime) = (h.runtime.store, h.runtime.runtime)
        #expect(await eventually {
            let row = (try? await store.requests(filter: "all", limit: 500))?.first { $0.id == id }
            guard let row, !StoreVocabulary.inFlight.contains(row.outcome) else { return false }
            return await runtime.snapshot().readingAfter != id
        })
        return try await h.runtime.row(id)
    }

    /// Refused once is the answer to that id for good, even if the retry carries what is shown now; a
    /// new tap has a new id.
    @Test func aRetryOfTheSameIdKeepsItsFirstAnswer() async throws {
        let h = try await Self.api(Self.offerNow())
        defer { h.cleanup() }
        let queue = Task { await h.commands.run(on: h.runtime.runtime) }
        defer { queue.cancel() }
        let old: Body = ["phase": "WAITING", "stationIds": Self.ids, "deviceId": NSNull(), "port": NSNull(), "startMs": NSNull()]
        let new: Body = ["phase": "ACCEPT_PENDING", "stationIds": Self.ids, "deviceId": Self.charger, "port": 1]
        let id = UUID()
        #expect(try await Self.post(h, Self.body(id, old)).0 == 202)
        #expect(try await Self.ended(h, id).note == ActionNotes.offerChanged)
        let calls = h.runtime.stub.requests.count
        for target in [old, new, nil] as [Body?] {
            #expect(try await Self.post(h, Self.body(id, target)).0 == 202, "received already")
        }
        #expect(try await Self.ended(h, id).outcome == "failed")
        #expect(h.runtime.stub.requests.count == calls, "nothing run again")
        #expect(h.runtime.stub.count(.leave) == 0)

        let tap = UUID()
        #expect(try await Self.post(h, Self.body(tap, new)).0 == 202)
        #expect(try await Self.ended(h, tap).outcome == "finished")
        #expect(try await Self.post(h, Self.body(tap, new)).0 == 202)
        #expect(h.runtime.stub.count(.leave) == 1, "once, retry or not")
    }

    @Test func aBadTargetIs400AndNullIsNone() async throws {
        let h = try await Self.api(StubActionBodies.waiting)
        defer { h.cleanup() }
        for bad in ["WAITING", [:], ["phase": "waiting", "stationIds": [1]], ["phase": "WAITING"],
                    ["phase": "WAITING", "stationIds": [1], "place": 3]] as [Any] {
            let (status, text) = try await Self.post(h, Self.body(UUID(), bad))
            #expect(status == 400 && text.contains(APIInput.targetRule), "\(bad): \(text)")
        }
        #expect(h.runtime.stub.actionRequests.isEmpty)
        #expect(try await Self.post(h, Self.body(UUID(), NSNull())).0 == 202)
        #expect(try await Self.post(h, Self.body(UUID(), nil)).0 == 202)
    }

    /// What the snapshot shows while waiting comes back in a Leave as it is.
    @Test func theSnapshotsTargetIsTakenAsItIs() async throws {
        let h = try await Self.api(StubActionBodies.waiting)
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        await h.runtime.runFor(400)
        let data = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.runtime.snapshot()))
        let snapshot = try #require(try JSONSerialization.jsonObject(with: data) as? Body)
        #expect((snapshot["capabilities"] as? Body)?["leaveTarget"] as? Bool == true)
        let target = try #require(snapshot["target"] as? Body)
        #expect(target["phase"] as? String == "WAITING")
        let queue = Task { await h.commands.run(on: h.runtime.runtime) }
        defer { queue.cancel() }
        let id = UUID()
        #expect(try await Self.post(h, Self.body(id, target)).0 == 202)
        #expect(try await Self.ended(h, id).outcome == "finished")
    }

    // MARK: - Nothing new in a pushed card

    /// The released app compares the whole text of a card's origin: byte for byte what 0.3.41 pushes (this
    /// test passes there as it is).
    @Test func aPushedCardsOriginIsAsItWas() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let line = try #require(await h.pushesSent().last).contentState().origin
        #expect(line == #"hearth-brain-v1:{"scope":"scope-home","target":{"deviceId":null,"phase":"WAITING","#
            + #""port":null,"startMs":null,"stationIds":[13104611]}}"#)
    }
}
