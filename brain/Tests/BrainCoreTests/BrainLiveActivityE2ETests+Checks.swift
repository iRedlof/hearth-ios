import Foundation
import HearthCore
import Testing
@testable import BrainCore

// The checks of `BrainLiveActivityE2ETests`, over every Live Activity push of one run.
extension LiveE2ERun {
    /// The phase and deadline the phone should be shown for `state`, read by the brain, at `shownAt`.
    /// A snooze past its end is back in line: live, ChargePoint went on saying PASS for a while after
    /// the end, and the owner is back in line then (`BrainSnoozeEndPushTests`, the 15:13 snooze).
    static func expected(_ state: LineState, shownAt: Date) -> (phase: CpLivePhase, deadline: Date?)? {
        switch state.step {
        case .out: return nil
        case .waiting: return (.inLine, nil)
        case .offer(_, let deadline, _): return (.offer, date(deadline))
        case .snoozed(_, let deadline): return shownAt >= date(deadline) ? (.inLine, nil) : (.snoozed, date(deadline))
        case .held(_, let deadline, _): return (.held, date(deadline))
        case .charging: return (.charging, nil)
        case .plugOut: return (.done, nil)
        }
    }

    /// Each push shows what ChargePoint showed at the reading it carries (`checkedAt`): the phase,
    /// the deadline, the place in line, the snoozes left, the charger and the session's numbers.
    func expectEveryPushShowsWhatChargePointShowed(_ pushes: [StampedPush]) throws {
        #expect(!pushes.isEmpty)
        for (index, p) in pushes.enumerated() {
            let content = try p.push.contentState()
            let what = "push \(index) (\(p.push.event ?? "?"), \(content.phase), +\(Int(p.at.timeIntervalSince(t0))) s)"
            #expect(content.site == Self.site, "\(what)")
            #expect(!content.autoOn, "\(what): Auto stayed off")
            let checked = try #require(content.checkedAt, "\(what): no Checked time")
            let status = try #require(line.lastRead(.userStatus, atOrBefore: checked, before: p.readsBefore),
                                      "\(what): no read at its Checked time")
            let expected = try #require(Self.expected(status.state, shownAt: p.at), "\(what): pushed while out of line")
            #expect(content.phase == expected.phase, "\(what): ChargePoint showed \(status.state.step)")
            #expect(content.deadline == expected.deadline, "\(what): deadline")
            switch content.phase {
            case .inLine:
                let place = line.lastRead(.inlineStatus, atOrBefore: checked, before: p.readsBefore)?.state.position
                #expect(content.place == place, "\(what): the place in line last read")
            case .offer, .held:
                #expect(content.snoozesLeft == status.state.snoozesLeft, "\(what): snoozes left")
                #expect(content.level == "P3", "\(what)")
                #expect(content.charger == FakeLine.chargerShort, "\(what)")
            case .charging:
                let numbers = line.lastRead(.chargingDetail, atOrBefore: checked, before: p.readsBefore)?.numbers
                #expect(content.kwh == numbers?.energyKwh, "\(what): kWh last read")
                #expect(content.charger == FakeLine.chargerShort, "\(what)")
                // The card beside it (the phone view the push came from): kW and minutes too.
                let drawn = line.lastRead(.chargingDetail, atOrBefore: p.at, before: p.readsBefore)?.numbers
                #expect(p.charging?.powerKw == drawn?.powerKw, "\(what): kW")
                #expect(p.charging?.energyKwh == drawn?.energyKwh, "\(what): kWh on the card")
                #expect(p.charging?.minutes == drawn?.minutes, "\(what): minutes")
            case .snoozed, .done:
                break
            }
        }
    }

    /// Who gets what, in what order: the activity's own token (a widget Join's first push starts it
    /// by push), every step in order with nothing older after something newer, and one end, last.
    func expectOrderAndOneEnd(_ pushes: [StampedPush], path: BrainLiveActivityE2ETests.StartPath) throws {
        let events = pushes.map { $0.push.event ?? "?" }
        let first = path == .widgetPushToStart ? "start" : "update"
        #expect(events.first == first, "\(events)")
        #expect(events.filter { $0 == "end" }.count == 1, "exactly one end: \(events)")
        #expect(events.last == "end", "the end is the last push: \(events)")
        #expect(events.dropFirst().dropLast().allSatisfy { $0 == "update" }, "\(events)")
        for p in pushes {
            let token = p.push.event == "start" ? PushFixtures.start : PushFixtures.activity
            #expect(p.push.token == token, "\(p.push.event ?? "?") went to the wrong token")
        }
        let end = try #require(pushes.last)
        #expect(try end.push.contentState().phase == .done)
        #expect(end.push.aps["dismissal-date"] as? Int == 0, "F-68: the Complete card leaves at once")

        // Never older after newer: ActivityKit's timestamp strictly rises, and so does the reading.
        let stamps = pushes.map { $0.push.aps["timestamp"] as? Int ?? 0 }
        #expect(zip(stamps, stamps.dropFirst()).allSatisfy { $0 < $1 }, "timestamps \(stamps)")
        let checked = try pushes.map { try #require(try $0.push.contentState().checkedAt) }
        #expect(zip(checked, checked.dropFirst()).allSatisfy { $0 <= $1 }, "a push carried an older reading")

        // Every step the phone should show, in order, and no other.
        let phases = try pushes.map { try $0.push.contentState().phase }
        let steps = phases.enumerated().filter { $0.offset == 0 || phases[$0.offset - 1] != $0.element }.map(\.element)
        #expect(steps == [.inLine, .offer, .snoozed, .inLine, .offer, .held, .charging, .done], "\(steps)")
    }

    /// Priority 10 for anything the owner sees change; 5 only when the "Checked" time alone moved,
    /// or, while charging, only the session's numbers (kWh, its speed line) did (0.3.15: they keep
    /// APNs' budget for state changes).
    func expectPriorities(_ pushes: [StampedPush]) throws {
        var checkedOnly = 0
        var numbersOnly = 0
        for (index, p) in pushes.enumerated() where index > 0 && p.push.event == "update" {
            let before = try pushes[index - 1].push.contentState()
            let now = try p.push.contentState()
            let what = "push \(index) (\(now.phase), +\(Int(p.at.timeIntervalSince(t0))) s)"
            if pushes[index - 1].push.event == "start" {
                // The activity started by push sent its token: its first update goes at once.
                #expect(p.push.priority == "10", "\(what): a new activity's first update")
                continue
            }
            switch Self.change(from: before, to: now) {
            case .checked:
                checkedOnly += 1
                #expect(p.push.priority == "5", "\(what): a Checked-only refresh can wait")
            case .numbers:
                numbersOnly += 1
                #expect(p.push.priority == "5", "\(what): the session's numbers alone can wait")
            case .visible:
                #expect(p.push.priority == "10", "\(what): a visible change is urgent")
            case .none:
                Issue.record("\(what): pushed with nothing changed, not even the reading")
            }
        }
        #expect(checkedOnly >= 1, "the long wait at #1 had a Checked-only refresh")
        #expect(numbersOnly >= Int(Self.chargeSeconds / LiveE2EBound.chargingNumbers) - 1,
                "the charging numbers moved, quietly, at each reading after the first")
    }

    enum Change { case none, checked, numbers, visible }

    /// What changed on the activity between two pushes, as the owner sees it.
    static func change(from before: CpLiveContent, to now: CpLiveContent) -> Change {
        var same = before
        same.checkedAt = now.checkedAt
        if same.showsSame(as: now) { return before.checkedAt == now.checkedAt ? .none : .checked }
        guard before.phase == .charging, now.phase == .charging,
              before.portNote?.slowed == now.portNote?.slowed else { return .visible }
        same.kwh = now.kwh
        same.sessionKw = now.sessionKw
        same.sessionMinutes = now.sessionMinutes
        same.canStop = now.canStop
        same.portNote = now.portNote
        return same.showsSame(as: now) ? .numbers : .visible
    }

    /// Each change reaches the phone within its bound, in the order it happened, and the activity
    /// is never left quiet longer than a refresh.
    func expectEveryChangeInTime(_ pushes: [StampedPush]) throws {
        var lastIndex = -1
        for mark in marks {
            let index = try #require(pushes.firstIndex { $0.at >= mark.at && $0.content.map(mark.shows) == true },
                                     "\(mark.label): never shown")
            let late = pushes[index].at.timeIntervalSince(mark.at)
            #expect(late <= mark.within, "\(mark.label): shown \(late) s after it happened (bound \(mark.within) s)")
            #expect(index > lastIndex, "\(mark.label): shown out of order")
            lastIndex = index
        }
        let gaps = zip(pushes, pushes.dropFirst()).map { $1.at.timeIntervalSince($0.at) }
        #expect(gaps.allSatisfy { $0 <= LiveE2EBound.quiet }, "longest quiet spell \(gaps.max() ?? 0) s")
    }

    /// While charging the numbers move on the activity over several readings, each within the
    /// charging-detail bound of the one before.
    func expectChargingNumbersMove(_ pushes: [StampedPush]) throws {
        let charging = pushes.filter { $0.content?.phase == .charging }
        let kwh = charging.compactMap { $0.content?.kwh }
        #expect(kwh.count == charging.count, "every charging push carries its kWh")
        // One reading of the numbers per bound at least, over the whole charge.
        let readings = Int(Self.chargeSeconds / LiveE2EBound.chargingNumbers)
        #expect(kwh.count >= readings, "the kWh moved over \(readings)+ readings: \(kwh)")
        #expect(zip(kwh, kwh.dropFirst()).allSatisfy { $0 < $1 }, "kWh only rises: \(kwh)")
        let minutes = charging.compactMap { $0.charging?.minutes }
        #expect(zip(minutes, minutes.dropFirst()).allSatisfy { $0 < $1 }, "minutes only rise: \(minutes)")
        let plugIn = try #require(plugInAt)
        let times = [plugIn] + charging.map(\.at)
        let gaps = zip(times, times.dropFirst()).map { $1.timeIntervalSince($0) }
        #expect(gaps.allSatisfy { $0 <= LiveE2EBound.chargingNumbers }, "charging gaps \(gaps)")
    }
}
