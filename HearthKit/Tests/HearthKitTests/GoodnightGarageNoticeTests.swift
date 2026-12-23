import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The garages Goodnight closes have a notice of their own until they are read shut (QA-302): the run may end first.
@Suite("Goodnight's garage is told until it is shut (QA-302)")
struct GoodnightGarageNoticeTests {
    typealias House = GoodnightHouse
    private static let close = "/api/services/cover/close_cover"
    private static let cant = "Can't confirm the garage closed / Check again", didnt = "Garage didn't close / Tap to check"
    private static let left = "cover.test_left", right = "cover.test_right"

    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var (all, own) = ([String](), [String]())
        let store: GoodnightRunStore
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        init() { store = GoodnightRunStore(directory: folder) }
        deinit { try? FileManager.default.removeItem(at: folder) }
        /// The garages' notice, and Goodnight's own, in order.
        var log: [String] { lock.withLock { all } }
        var goodnights: [String] { lock.withLock { own } }
        /// iOS takes the garages' notice only once this says so.
        var taken: (@Sendable () -> Bool)?
        private static func line(_ notice: GoodnightNotice, _ after: TimeInterval?) -> String {
            (after.map { "in \(Int($0.rounded())): " } ?? "now: ") + notice.title + " / " + notice.body
        }
        var alert: GoodnightGarageAlert {
            var alert = GoodnightGarageAlert(show: { notice, after in
                if let taken = self.taken { for _ in 0..<2_000 where !taken() { try? await Task.sleep(for: .milliseconds(5)) } }
                self.lock.withLock { self.all.append(Self.line(notice, after)) }
            }, remove: { self.lock.withLock { self.all.append("removed") } })
            if taken != nil { alert.limit = .milliseconds(20) }
            return alert
        }
        func goodnight(_ house: House, doors: [String] = [], commanded: @escaping @Sendable (String, Date) throws -> PersonCommand? = { _, _ in nil }) async -> String {
            let clock = house.clock(), ha = house.haConfig(doors: doors, garage: doors.isEmpty ? House.garage : nil)
            let own = GoodnightAlert(show: { notice, after in self.lock.withLock { self.own.append(Self.line(notice, after)) } },
                                     remove: { self.lock.withLock { self.own.append("removed") } })
            return await own.covering(clock, home: "home", store: store, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha)) { ours, open in
                await house.run(ha: ha, clock: clock, ours: ours, commanded: commanded, open: open, watch: self.alert.watch(home: "home", store: self.store))
            }
        }
        /// Hearth reads these garages.
        func read(_ house: House, _ ids: [String] = [House.garage], home: String = "home") async throws {
            var readings: [String: HaStateReading] = [:]
            for id in ids {
                let json = try await house.client(house.haConfig()).stateJson(id)
                readings[id] = HaStateReading(entityID: id, json: json, checkedAt: house.clock().now)
            }
            await alert.settle(by: readings, home: home, store: store, now: house.clock().now)
        }
    }

    private static func closing(_ seconds: TimeInterval) -> House { let house = House(); house.closing = seconds; return house }

    // MARK: - In the run

    @Test func itsNoticeIsWithIOSBeforeTheCloseLeavesAndGoesOnceItIsShut() async throws {
        let (house, phone) = (House(), Phone())
        house.onItsWay = { if $0 == Self.close { #expect(phone.log == ["in 180: " + Self.cant]) } }
        #expect(await phone.goodnight(house) == "Goodnight completed successfully.")
        #expect(phone.log == ["in 180: " + Self.cant, "removed"])
        #expect(try phone.store.garages() == nil)
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1)
        #expect(houseSafetyAlertPresentsInForeground(GoodnightGarageAlert.id) && GoodnightGarageAlert.id != GoodnightAlert.id)
    }

    /// While it is watched, Goodnight's own notice leaves it out: one garage notice, never two.
    @Test func goodnightsOwnNoticeLeavesItOut() async {
        let (house, phone) = (Self.closing(60), Phone())
        #expect(await phone.goodnight(house) == "The garage was still closing. Check that it shut.")
        #expect(phone.log == ["in 180: " + Self.cant])
        #expect(phone.goodnights.dropFirst().allSatisfy { !$0.contains("garage") }, "\(phone.goodnights)")
        #expect(phone.goodnights.last == "removed")

        // Nobody saw the answer.
        let (late, other) = (Self.closing(200), Phone())
        late.before = { if $0 == 0 { late.pass(40) } }
        _ = await other.goodnight(late)
        #expect(other.log == ["in 180: " + Self.cant] && other.goodnights.last == "removed")

        // With a door that failed too, only that one.
        let (door, third) = (Self.closing(200), Phone())
        door.ignored = [House.door]
        door.before = { if $0 == 0 { door.pass(40) } }
        _ = await third.goodnight(door)
        #expect(third.goodnights.last == "now: Goodnight didn't finish / No answer from the lock.")
    }

    /// The run tells it itself: the garage's own notice goes.
    @Test func whatTheRunTellsIsNotToldTwice() async throws {
        let refused = House(); refused.status = [Self.close: 400]
        let open = House(); open.ignored = [House.garage]
        open.onItsWay = { if $0 == "/api/services/light/turn_off" { open.pass(70) } }       // so it is read long enough after
        for (house, words) in [(refused, "Garage wasn't closed."), (open, "Garage didn't close.")] {
            let phone = Phone()
            #expect(await phone.goodnight(house) == "Goodnight didn't finish. " + words)
            #expect(phone.log == ["in 180: " + Self.cant, "removed"])
            #expect(try phone.store.garages() == nil)
        }
        // And in its notice, when nobody saw the answer.
        let (late, phone) = (House(), Phone())
        late.ignored = [House.garage]
        late.onItsWay = { if $0 == "/api/services/light/turn_off" { late.pass(70) } }
        _ = await phone.goodnight(late)
        #expect(phone.log.last == "removed")
        #expect(phone.goodnights.last == "now: Goodnight didn't finish / Test garage didn't close.")
    }

    /// Still open too soon to say more: it stays watched, and a later reading says how it ended.
    @Test func oneStillOpenIsWatchedOn() async throws {
        let (house, phone) = (House(), Phone())
        house.ignored = [House.garage]
        #expect(await phone.goodnight(house) == "Goodnight didn't finish. The garage was still open. Check that it shut.")
        #expect(phone.log == ["in 180: " + Self.cant] && phone.goodnights.last == "removed")
        house.pass(45)
        try await phone.read(house)
        #expect(phone.log.last == "now: " + Self.didnt)
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1)
    }

    /// The first reading after its 60 s fails: the one half a minute later decides. With neither, its first notice comes: nobody knows.
    @Test(arguments: [false, true]) func theSecondReadingDecidesWhenTheFirstFails(works: Bool) async throws {
        let (house, phone) = (House(), Phone())
        _ = await phone.alert.watch(home: "home", store: phone.store).began(House.garage, House.tap)
        for at in [66.0, 96] {
            house.pass(House.tap.addingTimeInterval(at).timeIntervalSince(house.clock().now))
            try await phone.read(house, at == 96 && works ? [House.garage] : [])
        }
        #expect(phone.log == ["in 180: " + Self.cant] + (works ? ["now: " + Self.didnt] : []))
    }

    @Test func aGarageFoundClosingIsWatchedToo() async {
        let (house, phone) = (House([House.cover(House.garage, "closing")] + House.secure), Phone())
        #expect(await phone.goodnight(house) == "The garage was still closing. Check that it shut.")
        #expect(phone.log == ["in 180: " + Self.cant])
        #expect(!house.services().contains("cover/close_cover"))
    }

    /// The Close waits 2 s for iOS at most; a notice taken after the garage was shut goes again.
    @Test func theCloseDoesntWaitForIOS() async throws {
        #expect(Phone().alert.limit == .seconds(2))
        let (house, phone) = (House(), Phone())
        phone.taken = { [weak phone] in phone?.log.contains("removed") != false }      // only once it is over
        let began = Date()
        #expect(await phone.goodnight(house) == "Goodnight completed successfully.")
        #expect(Date().timeIntervalSince(began) < 5)
        for _ in 0..<400 where phone.log.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(phone.log == ["removed", "in 180: " + Self.cant, "removed"], "it came late, and went again")
    }

    // MARK: - After it

    @Test func aLaterReadingSaysHowItEnded() async throws {
        for (ends, last) in [("closed", "removed"), ("open", "now: " + Self.didnt), ("opening", "now: " + Self.didnt), ("closing", "in 180: " + Self.cant),
                             ("unavailable", "in 180: " + Self.cant)] {
            let (house, phone) = (Self.closing(600), Phone())
            _ = await phone.goodnight(house)
            house.pass(45)
            house.set(House.garage, ends)
            try await phone.read(house, home: "another home")
            #expect(phone.log.count == 1)
            try await phone.read(house)
            try await phone.read(house)
            #expect(phone.log.last == last && phone.log.count <= 2, "\(ends): once")
            house.set(House.garage, "closed")
            try await phone.read(house)
            #expect(phone.log.last == "removed")
            #expect(try phone.store.garages() == nil)
        }
        // Never a second Close.
        let (house, phone) = (Self.closing(600), Phone())
        _ = await phone.goodnight(house)
        house.pass(60)
        house.set(House.garage, "open")
        try await phone.read(house)
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1)
    }

    /// Open right after the Close may only be old news, and long after it someone may have opened it.
    @Test(arguments: [(31.0, false), (64, false), (65.01, true), (599, true), (601, false)]) func openCountsOnlyForAWhile(after: TimeInterval, told: Bool) async throws {
        let (house, phone) = (House(), Phone())
        _ = await phone.alert.watch(home: "home", store: phone.store).began(House.garage, House.tap)
        house.pass(after - house.latency)
        try await phone.read(house)
        #expect(phone.log == ["in 180: " + Self.cant] + (told ? ["now: " + Self.didnt] : []))
    }

    /// Read shut before its Close left: that says nothing about the Close.
    @Test func aReadingFromBeforeTheCloseSettlesNothing() async throws {
        let (house, phone) = (House(), Phone())
        house.set(House.garage, "closed")
        let json = try await house.client(house.haConfig()).stateJson(House.garage)
        _ = await phone.alert.watch(home: "home", store: phone.store).began(House.garage, House.tap)
        for (age, log) in [(-1.0, 1), (0, 1), (1, 2)] {
            await phone.alert.settle(by: [House.garage: HaStateReading(entityID: House.garage, json: json, checkedAt: House.tap.addingTimeInterval(age))],
                                     home: "home", store: phone.store, now: House.tap.addingTimeInterval(5))
            #expect(phone.log.count == log, "\(age): \(phone.log)")
        }
        #expect(phone.log.last == "removed")
    }

    /// The card's own command to it has its own answer.
    @Test func thePersonsOwnCommandEndsIt() async throws {
        let (house, phone) = (Self.closing(60), Phone())
        _ = await phone.goodnight(house)
        await phone.alert.superseded("cover.another", home: "home", store: phone.store, now: house.clock().now)
        #expect(phone.log.count == 1)
        await phone.alert.superseded(House.garage, home: "home", store: phone.store, now: house.clock().now)
        #expect(phone.log.last == "removed")
        #expect(try phone.store.garages() == nil)
    }

    /// The next Goodnight finds it shut, or sends its own Close: the time counts from that one. An older run's end leaves it.
    @Test func theNextGoodnightTakesItOver() async throws {
        let (house, phone) = (Self.closing(60), Phone())
        _ = await phone.goodnight(house)
        house.pass(60)
        #expect(await phone.goodnight(house) == "Goodnight completed successfully.")
        #expect(phone.log.last == "removed")

        let watch = phone.alert.watch(home: "home", store: phone.store)
        _ = await watch.began(House.garage, House.tap)
        _ = await watch.began(House.garage, House.tap.addingTimeInterval(100))
        await watch.ended(House.garage, House.tap, House.tap.addingTimeInterval(101))
        #expect(try phone.store.garages()?.doors.map(\.since) == [House.tap.addingTimeInterval(100)])
    }

    /// Several garages share the one notice, which stays as it is until the last one is shut.
    @Test func severalGaragesHaveOneNotice() async throws {
        let house = House([House.cover(Self.left, "open", name: "Test left"), House.cover(Self.right, "open", name: "Test right")] + House.secure)
        house.closing = 600
        let phone = Phone()
        _ = await phone.goodnight(house, doors: [Self.left, Self.right])
        let up = phone.log
        #expect(up.allSatisfy { $0 == "in 180: " + Self.cant })
        #expect(phone.store.garagesToRead(besides: [:], home: "home", now: house.clock().now) == [Self.left, Self.right])
        house.set(Self.left, "closed")
        try await phone.read(house, [Self.left, Self.right])
        #expect(phone.log == up)
        #expect(phone.store.garagesToRead(besides: [:], home: "home", now: house.clock().now) == [Self.right])
        house.pass(700)
        #expect(phone.store.garagesToRead(besides: [:], home: "home", now: house.clock().now) == [])
        house.set(Self.right, "closed")
        try await phone.read(house, [Self.right])
        #expect(phone.log == up + ["removed"])
    }

    /// QA-335: a widget waits for these. Home Assistant answers for one garage and never for the other: read at the same
    /// time, over within the limit, and what was answered counts.
    @Test func theOtherGaragesAreReadTogetherAndNotForLong() async throws {
        let phone = Phone(), t = House.tap
        var alert = phone.alert
        #expect(alert.readLimit == .seconds(5))
        alert.readLimit = .milliseconds(300)
        for id in [Self.left, Self.right] { _ = await alert.watch(home: "home", store: phone.store).began(id, t) }
        let began = Date()
        await alert.settle(by: [:], home: "home", store: phone.store, now: { t.addingTimeInterval(20) }) { id in
            if id == Self.left { try? await Task.sleep(for: .seconds(30)); return nil }
            return #"{"entity_id":"\#(id)","state":"closed"}"#
        }
        #expect(Date().timeIntervalSince(began) < 10)
        #expect(try phone.store.garages()?.doors.map(\.id) == [Self.left])
    }

    /// As old as its request, only the check's own home is asked, and nothing it knows already.
    @Test func onlyWhatIsNeededIsRead() async throws {
        let phone = Phone(), t = House.tap
        _ = await phone.alert.watch(home: "home", store: phone.store).began(Self.left, t)
        final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [String] = []
            var all: [String] { lock.withLock { stored } }
            func add(_ id: String) { lock.withLock { stored.append(id) } }
        }
        let asked = Asked(), open = #"{"entity_id":"\#(Self.left)","state":"open"}"#
        await phone.alert.settle(by: [:], home: "other", store: phone.store, now: { t.addingTimeInterval(70) }) { asked.add($0); return open }
        await phone.alert.settle(by: [Self.left: HaStateReading(entityID: Self.left, json: open, checkedAt: t.addingTimeInterval(30))],
                                 home: "home", store: phone.store, now: { t.addingTimeInterval(70) }) { asked.add($0); return open }
        #expect(asked.all.isEmpty)
        // Asked at 60 s, answered at 70: open doesn't count yet.
        await phone.alert.settle(by: [:], home: "home", store: phone.store, now: { t.addingTimeInterval(asked.all.isEmpty ? 60 : 70) }) { asked.add($0); return open }
        #expect(asked.all == [Self.left])
        #expect(try phone.store.garages()?.doors.map(\.isOpen) == [false])
    }

    @Test func aWidgetReadsItAMinuteAndAMinuteAndAHalfLater() async {
        let phone = Phone()
        _ = await phone.alert.watch(home: "home", store: phone.store).began(House.garage, House.tap)
        for (now, next) in [(0.0, 65.0), (64, 65), (65, 95), (95, nil)] as [(TimeInterval, TimeInterval?)] {
            #expect(phone.store.garagesReadAt(after: House.tap.addingTimeInterval(now)) == next.map(House.tap.addingTimeInterval))
        }
    }

    /// Without a shared folder nothing watches it, so Goodnight's own notice names it.
    @Test func unwatchedItStaysInGoodnightsNotice() async {
        let house = Self.closing(60)
        let result = await house.run(watch: Phone().alert.watch(home: "home", store: nil))
        #expect(result.notice == GoodnightNotice(title: "Goodnight", body: "Test garage was still closing. Check that it shut."))
        let door = Self.closing(60); door.ignored = [House.door]
        #expect(await door.run().notice?.title == "Goodnight didn't finish")
    }

    // MARK: - The app's side

    @Test func theAppPutsItUpReadsForItAndEndsIt() throws {
        func source(_ path: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../" + path), encoding: .utf8)
        }
        let shared = try source("Shared/GoodnightShared.swift")
        #expect(shared.contains("show: { await HouseNotify.replace(id: GoodnightGarageAlert.id, title: $0.title, body: $0.body, after: $1) },"), "with Safety alerts off too")
        #expect(shared.contains("await settleGarages(context.readings, config)"))
        #expect(shared.contains("await garageAlert.settle(by: known, home: config.baseUrl, store: store) { try? await client.stateJson($0) }"))
        #expect(shared.contains("[store?.garagesReadAt(after: now)]"))
        #expect(try source("Shared/RunGoodnightIntent.swift").contains("watch: GoodnightShared.garageAlert.watch(home: haConfig.baseUrl, store: GoodnightShared.store)"))
        let door = try source("Shared/DoorActionIntent.swift")
        let ends = try #require(door.range(of: "await GoodnightShared.garageSuperseded(entityID, home: config.baseUrl)"))
        #expect(ends.lowerBound < (try #require(door.range(of: "result = try await runGarageStep("))).lowerBound)
    }
}
