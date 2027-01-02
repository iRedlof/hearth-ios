import Foundation
import Testing
@testable import HearthKit

/// What the Alarm card's panel says after an Arm or a Disarm that failed: the words stand whole, and while the alarm goes off they stand
/// with the door that set it off. Times are seconds after the readings, taken at 8:00 AM.
@Suite("A failed Disarm is said whole, and beside the door that set the alarm off")
struct AlarmRailMessageTests {
    private static let panel = ArmHoldHome.panel, lock = ArmHoldHome.lock, garage = ArmHoldHome.garage
    private static let shed = "binary_sensor.shed_door", side = "binary_sensor.side_door", attic = "binary_sensor.attic_door"
    private static func at(_ seconds: TimeInterval) -> Date { ArmHoldHome.at(seconds) }

    private static func reading(_ id: String, _ state: String, changed: TimeInterval, _ attributes: String) -> HaStateReading {
        HaStateReading(entityID: id,
            json: #"{"entity_id":"\#(id)","state":"\#(state)","last_changed":"\#(at(changed).ISO8601Format())","attributes":{\#(attributes)}}"#,
            checkedAt: at(0))
    }

    /// The alarm changed at 6:59:30. The shed opened then, any other door in `open` an hour before; `failed`: their latest reading failed. `sensor`: one more door that reads open.
    private static func card(_ state: String = "triggered", open: [String] = [shed], failed: [String] = [], doors: Bool = true,
                             garage cover: String = "closed",
                             sensor: (name: String, deviceClass: String)? = nil, operation: AlarmOperation? = nil, at seconds: TimeInterval = 100) throws -> AlarmSnapshot {
        let names = doors ? [(shed, "Shed Door"), (side, "Side Door"), (attic, "Attic Door")] : [], extra = "binary_sensor.extra"
        let ids = String(decoding: try JSONEncoder().encode([garage] + names.map(\.0) + (sensor == nil ? [] : [extra])), as: UTF8.self)
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: panel, lockId: lock, lockName: "Front Door",
                              doorIdsJson: ids, doorsChosen: true, garageId: garage)
        var readings = [
            panel: reading(panel, state, changed: -3630, #""supported_features":7"#),
            lock: reading(lock, "locked", changed: -7200, ""),
            garage: reading(garage, cover, changed: -7200, #""supported_features":11,"device_class":"garage","friendly_name":"Garage""#),
        ]
        for (id, name) in names {
            readings[id] = reading(id, open.contains(id) ? "on" : "off", changed: id == shed ? -3630 : -7200,
                                   #""device_class":"door","friendly_name":"\#(name)""#)
        }
        if let sensor {
            readings[extra] = reading(extra, "on", changed: -7200, #""device_class":"\#(sensor.deviceClass)","friendly_name":"\#(sensor.name)""#)
        }
        let failures = Dictionary(uniqueKeysWithValues: failed.map { ($0, HaStateFailure(message: "Can't reach home", checkedAt: at(10))) })
        return alarmStoredSnapshot(HaStoreSnapshot(config: config, scope: "fixture", readings: readings, alarmOperation: operation,
                                                   failures: failures),
                                   now: at(seconds), zone: .gmt, locale: Locale(identifier: "en_US"))
    }

    enum Failure: String, CaseIterable, Sendable { case notSent = "not sent", noAnswer = "no answer", refused, interrupted = "interrupted before it was sent" }

    private static func ended(_ failure: Failure, action: String = "disarm") -> AlarmOperation {
        var operation = AlarmOperation(entityID: action == "lock" ? lock : panel, action: action, startedAt: at(20),
                                       error: failure == .refused ? "Home Assistant replied 400" : nil)
        operation.endedAt = at(60)
        switch failure {
        case .refused: break
        case .interrupted: operation.endUnanswered()
        case .notSent, .noAnswer: operation.endUnanswered(sent: failure == .noAnswer)
        }
        return operation
    }
    private static let words: [Failure: String] = [.notSent: "Disarm wasn't sent", .noAnswer: "No answer from the alarm", .refused: "Didn't disarm",
                                                   .interrupted: "Didn't disarm"]

    // MARK: While the alarm goes off

    @Test("Each failed Disarm stands above the door that set the alarm off, on the card and for VoiceOver", arguments: Failure.allCases)
    func siren(failure: Failure) throws {
        let card = try Self.card(operation: Self.ended(failure)), words = try #require(Self.words[failure])
        let message = try #require(card.railMessage)
        #expect(message.line == words && message.door == "Shed · 6:59 AM" && message.doorName == "Shed")
        #expect(card.railDetail == words + "\nShed · 6:59 AM")
        #expect(card.railDetailHighlight == "Shed", "the door's name is underlined, not the words")
        let spoken = [Failure.notSent: "", .noAnswer: "", .refused: ", Home Assistant replied 400",
                      .interrupted: ", Update interrupted · Refresh to check"][failure] ?? ""
        #expect(card.railDetailSpoken == words + spoken + ", Shed · 6:59 AM")
        #expect(card.alarmKeyTitle(for: "disarm") == ([.refused, .interrupted].contains(failure) ? "Try again" : nil), "Disarm again, while it goes off")
        let quiet = try Self.card()
        #expect(card.actions == [.disarm] && card.stateWord == quiet.stateWord)
    }

    @Test("Its keys, colour and doors are those of the same card without a named door", arguments: Failure.allCases)
    func sirenKeepsTheRest(failure: Failure) throws {
        let with = try Self.card(operation: Self.ended(failure)), without = try Self.card(open: [], operation: Self.ended(failure))
        #expect(with.actions == without.actions && with.doorAction == without.doorAction && with.tone == without.tone)
        #expect(with.alarmKeyTitle(for: "disarm") == without.alarmKeyTitle(for: "disarm"))
        #expect(with.commandFeedback == without.commandFeedback && with.commandError == without.commandError)
        #expect(with.garage?.action == without.garage?.action)
    }

    @Test("A running Disarm, a failed Lock and a failed Arm leave the door's line as it was")
    func sirenOtherCommands() throws {
        let running = AlarmOperation(entityID: Self.panel, action: "disarm", startedAt: Self.at(95))
        for operation in [nil, running] {
            let card = try Self.card(operation: operation)
            #expect(card.railMessage == nil && card.railDetail == "Shed · 6:59 AM")
        }
        var lock = Self.ended(.refused, action: "lock")
        lock.outcome = .wrongEnd
        let card = try Self.card(operation: lock)
        #expect(card.operationFailed && card.railMessage == nil && card.railDetail == "Shed · 6:59 AM")
        let arm = try Self.card(operation: Self.ended(.notSent, action: "armAway"))
        #expect(arm.railMessage == nil && arm.railDetail == "Didn't arm\nShed open")
    }

    @Test("Has that door shut, there is no door to name: the words stand alone", arguments: Failure.allCases)
    func sirenDoorShut(failure: Failure) throws {
        let card = try Self.card(open: [], operation: Self.ended(failure))
        #expect(card.railDetail == Self.words[failure] && card.railDetailHighlight == nil && card.railMessage?.door == nil)
    }

    @Test("Where the table has no room the other open doors are named or counted, never the one that is named already")
    func others() throws {
        func others(_ open: [String], failed: [String] = []) throws -> [String?] {
            let message = try #require(try Self.card(open: open, failed: failed, operation: Self.ended(.notSent)).railMessage)
            return [message.others, message.othersSpoken]
        }
        #expect(try others([Self.shed]) == [nil, nil])
        #expect(try others([Self.shed, Self.side]) == ["Side open", "Side open"])
        #expect(try others([Self.shed, Self.side, Self.attic]) == ["Others · 2 open", "Others, 2 doors open"])
        #expect(try others([Self.shed, Self.side], failed: [Self.side]) == ["Side was open", "Side was open"])
        #expect(try others([Self.shed, Self.side, Self.attic], failed: [Self.side, Self.attic])
            == ["Others · 2 were open", "Others, 2 were open when last checked"])
        // No door set it off: today's line, every open door counted.
        #expect(try Self.card("armed_home", open: [Self.side, Self.attic], operation: Self.ended(.notSent)).railMessage?.others == "2 open")
    }

    @Test("A garage whose opener reads open is among them, whatever its own row says")
    func othersGarage() throws {
        func card(_ cover: String, open: [String] = [Self.shed], failed: [String] = [],
                  _ change: (inout AlarmGarageRow) -> Void = { _ in }) throws -> AlarmSnapshot {
            var card = try Self.card(open: open, failed: failed, garage: cover, operation: Self.ended(.notSent))
            if var garage = card.garage { change(&garage); card.garage = garage }
            return card
        }
        func row(_ card: AlarmSnapshot) -> String? { card.garage.map(alarmGarageStatusLines)?.last }
        let says = try card("open")
        #expect(row(says) == "Open" && says.railMessage?.others == "Garage open" && says.railMessage?.othersSpoken == "Garage open")
        let noAnswer = try card("open") { $0.held = widgetHeldLine(.garageClose, .noAnswer) }
        #expect(row(noAnswer)?.contains("Open") == false && noAnswer.railMessage?.others == "Garage open")
        let failedClose = try card("open") { $0.held = widgetHeldLine(.garageClose, .wrongEnd) }
        #expect(row(failedClose)?.contains("Open") == false && failedClose.railMessage?.others == "Garage open")
        let unread = try card("open", failed: [Self.garage])
        #expect(row(unread) == "Open" && unread.railMessage?.others == "Garage was open")
        #expect(try card("closing").railMessage?.others == "Garage open")
        #expect(try card("open", open: [Self.shed, Self.side]).railMessage?.others == "Others · 2 open")
        #expect(try card("closed").railMessage?.others == nil)
        #expect(says.railDetail == "Disarm wasn't sent\nShed · 6:59 AM", "only in place of the table")
    }

    @Test("The garage's own sensor isn't counted beside its opener; a sensor of another class, and the front door's, is a door of its own")
    func othersSensors() throws {
        func others(_ name: String, _ deviceClass: String, garage: String) throws -> String? {
            try Self.card(garage: garage, sensor: (name, deviceClass), operation: Self.ended(.notSent)).railMessage?.others
        }
        #expect(try others("Garage Door", "garage_door", garage: "open") == "Garage open")
        #expect(try others("Garage Door", "door", garage: "open") == "Others · 2 open")
        #expect(try others("Front Door", "door", garage: "closed") == "Front open")
    }

    @Test("A garage that Home Assistant calls unavailable isn't counted, and nothing in the message says that anything is shut",
          arguments: [[shed], [shed, side]])
    func othersUnavailable(open: [String]) throws {
        let card = try Self.card(open: open, garage: "unavailable", operation: Self.ended(.notSent)), message = try #require(card.railMessage)
        #expect(card.garage.map(alarmGarageStatusLines) == ["Unavailable"])
        #expect(message.others == (open.count == 1 ? nil : "Side open"))
        let texts = [message.line, message.spoken, message.others, message.othersSpoken, card.railDetail, card.railDetailSpoken].compactMap { $0 }
        #expect(!texts.contains { $0.localizedCaseInsensitiveContains("shut") || $0.contains("Garage") })
    }

    // MARK: Without the alarm going off

    @Test("An Arm or a Disarm that wasn't sent is said whole on any card; what else failed keeps its line",
          arguments: [("disarm", "armed_home"), ("armAway", "disarmed"), ("armHome", "disarmed")], [true, false])
    func quiet(command: (action: String, state: String), doors: Bool) throws {
        let words = command.action == "disarm" ? "Disarm wasn't sent" : "Arm wasn't sent"
        let card = try Self.card(command.state, open: [], doors: doors, operation: Self.ended(.notSent, action: command.action))
        #expect(card.railMessage?.line == words && card.railMessage?.door == nil && card.railDetail == words)
        #expect(card.railDetailSpoken == words + " · Check again", "as before")
        for failure in [Failure.noAnswer, .refused, .interrupted] {
            #expect(try Self.card(command.state, open: [], doors: doors, operation: Self.ended(failure, action: command.action)).railMessage == nil)
        }
    }

    @Test("An Arm that wasn't sent with a door open keeps its two lines")
    func quietArmWithDoor() throws {
        let card = try Self.card("disarmed", operation: Self.ended(.notSent, action: "armAway"))
        #expect(card.railMessage == nil && card.railDetail == "Didn't arm\nShed open")
    }

    // MARK: How they are drawn

    @Test("One row, then two, always every word: a \"not\" is never cut", arguments: Failure.allCases)
    func tries(failure: Failure) throws {
        let message = try #require(try Self.card(operation: Self.ended(failure)).railMessage)
        let rows = [Failure.notSent: ["Disarm", "wasn't sent"], .noAnswer: ["No answer", "from the alarm"]][failure] ?? ["Didn't", "disarm"]
        #expect(message.rows == rows && message.rows.joined(separator: " ") == message.line)
        let tries = alarmRailMessageTries(message, oneRow: [1, 0.88], twoRows: [1, 0.7], full: 20)
        #expect(tries.prefix(4) == [AlarmRailTry(rows: [message.line], size: .share(1)), AlarmRailTry(rows: [message.line], size: .share(0.88)),
                                    AlarmRailTry(rows: message.rows, size: .share(1)), AlarmRailTry(rows: message.rows, size: .share(0.7))])
        #expect(tries.dropFirst(4).allSatisfy { $0.rows == message.rows } && tries.last?.size == .points(11.5))
    }

    /// The card's text in points: its "Smaller" at iOS's normal text, that text itself, then larger ones.
    @Test("No size is under 11.5 points, none larger than the card's text, and each comes after a larger one", arguments: [10.8, 12, 13, 20, 40.5])
    func sizes(full: Double) {
        let shares = [1, 0.88, 0.8, 0.7]
        func points(_ sizes: [AlarmRailSize]) -> [Double] {
            sizes.map { size in switch size { case .share(let share): share * full; case .points(let points): points } }
        }
        #expect(points(alarmRailSizesToLeast(shares, full: full)).allSatisfy { $0 >= 11.5 && $0 <= max(full, 11.5) })
        #expect(points(alarmRailSizesToLeast(shares, full: full)).last == 11.5)
        let own = points(alarmRailSizes(shares, full: full))
        #expect(own == own.sorted(by: >) && !own.isEmpty)
        #expect(alarmRailSizes([1, 0.88], full: 12) == [.share(1), .points(11.5)], "not 10.6")
        #expect(alarmRailSizes([1, 0.88], full: 20) == [.share(1), .share(0.88)], "11.5 isn't tried on one row while a larger share is left")
    }

    @Test("\"Arm wasn't sent\" breaks in the same place")
    func armRows() throws {
        let message = try #require(try Self.card("disarmed", open: [], operation: Self.ended(.notSent, action: "armHome")).railMessage)
        #expect(message.rows == ["Arm", "wasn't sent"])
    }

    @Test("The panel draws them whole, before any other detail; its table goes first, and then its open doors get a line")
    func drawn() throws {
        let lines = try CpWidgetRefreshArrowTests.source("Shared/AlarmRailMessageLines.swift")
        #expect(lines.contains("if index < tries.count { tries[index].fixedSize() }"))
        #expect(lines.contains("alarmRailMessageTries(message, oneRow: Self.oneRow, twoRows: Self.twoRows, full: full)"))
        #expect(lines.contains("return fitted(whole + alarmRailSizesToLeast([1], full: full).map { doorName(name, font: font($0)) })"),
                "the time goes before the name")
        #expect(lines.components(separatedBy: "full: full)").count == 5 && !lines.contains("font(scale: textScale)"), "every size keeps to the least one")
        #expect(!lines.contains("BeaconRailDetailLine") && !lines.contains("minimumScaleFactor"), "which can cut a line that doesn't fit")
        let rail = try CpWidgetRefreshArrowTests.source("Shared/AlarmHouseRail.swift")
        let message = try #require(rail.range(of: "} else if let message {")), plain = try #require(rail.range(of: "            plainDetails(fit)\n"))
        #expect(message.upperBound < plain.lowerBound)
        #expect(rail.contains("message == nil ? AlarmHouseRailFit.choices : AlarmHouseRailFit.messageChoices, id: \\.self)"))
        #expect(rail.contains("let showsOthers = house != nil && fit.rowHeight == nil\n"), "the line for the others doesn't depend on the room")
        #expect(try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift").contains("message: snap.railMessage)"))
    }
}
